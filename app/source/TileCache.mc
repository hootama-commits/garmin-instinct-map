// 타일 캐시: 폰(Garmin Connect) 경유 일반 웹 요청(JSON)으로 선 좌표 타일을 받아 LRU로 보관
// 이 폰·시계 조합은 이미지 요청이 -300으로 막혀 있어 JSON 방식을 쓴다.
// 동시 요청 1건 · 화면 중심에서 가까운 타일 먼저 · 404(빈 땅)는 15분간 재요청 안 함
// 받은 선 좌표는 128px 흑백 그림으로 여러 틱에 나눠 한 번만 그리고 버린다.
// 받은 선 좌표는 시계 저장소(Storage)에도 DISK_CAP장까지 남겨, 앱을 다시 켜거나 폰이 끊겨도 폰 없이 다시 그린다.
// 도심 타일은 점 1,500개·풀면 약 26KB라, 매 화면 다시 그리면 워치독(실행 시간 초과)·메모리 초과로 앱이 죽는다.
import Toybox.Application;
import Toybox.Communications;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.System;
import Toybox.Time;
import Toybox.Timer;
import Toybox.WatchUi;

class TileCache {
    const PAGES = "https://hootama-commits.github.io/garmin-instinct-map/v/";   // 수도권(13~16)
    const R2 = "https://pub-b8b5b0f139db47ff9052de7f0563f6cc.r2.dev/v/";        // 전국(13~15)
    const CAP_W = 14274614;   // 수도권 상자(z16 월드 px) — areas.py의 capital과 같음
    const CAP_E = 14349180;
    const CAP_N = 6453674;
    const CAP_S = 6536028;
    const CAP = 10;
    const TILE = 128;
    const STEP_PTS = 250;    // 한 틱에 그릴 점 수 — 워치독에 걸리지 않을 만큼
    const STEP_MS = 50;
    const DISK_CAP = 40;     // 저장소에 남길 타일 수(값 1개 32KB·전체 한도는 기기별 미공개 → 가득 차면 오래된 것부터 지움)
    const TILE_VER = "t2";   // 서버 타일을 다시 만들면 올린다 → 저장해 둔 옛 타일을 전부 지움
    var tiles = {};          // key -> 128px 흑백 그림(BufferedBitmap)
    var job = null;          // 그리는 중인 타일 [key, 그리기 목록, 그림, 다음 순번]
    var stepTimer = new Timer.Timer();
    var order = [];          // LRU, 오래된 것이 앞
    var missing = {};        // key -> 실패 시각(초)
    var pending = null;      // 요청 중인 key
    var wanted = [];         // 이번 프레임에 필요한 [z, x, y, key, dist]
    var backoffUntil = 0;
    var lastCode = 0;
    var fetched = 0;
    var tries = 0;
    var disk = [];           // 저장소에 있는 key, 오래된 것이 앞
    var diskHits = 0;
    // 진단 화면용 계측(ms): 요청→응답 · 받은 뒤→그림 완성
    var reqAt = 0;
    var netSum = 0;
    var netN = 0;
    var netMax = 0;
    var rastAt = 0;
    var rastSum = 0;
    var rastN = 0;
    var rastMax = 0;

    function initialize() {
        if (!TILE_VER.equals(Application.Storage.getValue("tv"))) {
            Application.Storage.clearValues();
            Application.Storage.setValue("tv", TILE_VER);
        }
        var d = Application.Storage.getValue("idx");
        if (d instanceof Array) { disk = d; }
    }

    function beginFrame() {
        wanted = [];
    }

    // 타일 중심이 수도권 상자 안인지
    function inCapital(z, x, y) {
        var s = 16 - z;
        var cx = ((x * 128 + 64) << s);
        var cy = ((y * 128 + 64) << s);
        return cx >= CAP_W && cx <= CAP_E && cy >= CAP_N && cy <= CAP_S;
    }

    function get(z, x, y, dist) {
        if (z == 16 && !inCapital(z, x, y)) { return null; }   // 전국 타일은 15까지
        var key = "" + z + "/" + x + "/" + y;
        var bmp = tiles.get(key);
        if (bmp != null) {
            touch(key);
            return bmp;
        }
        var m = missing.get(key);
        if (m != null) {
            if (Time.now().value() - m < 900) { return null; }
            missing.remove(key);
        }
        if ((pending == null || !pending.equals(key)) && (job == null || !job[0].equals(key))) {
            wanted.add([z, x, y, key, dist]);
        }
        return null;
    }

    function pump() {
        if (pending != null || job != null || wanted.size() == 0) { return; }
        var best = 0;
        for (var i = 1; i < wanted.size(); i++) {
            if (wanted[i][4] < wanted[best][4]) { best = i; }
        }
        var w = wanted[best];
        if (diskIndex(w[3]) >= 0) {   // 저장소에 있으면 폰 없이 바로 그림
            var ops = Application.Storage.getValue("k" + w[3]);
            if (ops instanceof Array) {
                wanted = [];
                diskTouch(w[3]);
                diskHits++;
                startRaster(w[3], ops);
                return;
            }
            diskRemove(w[3]);
        }
        var now = Time.now().value();
        if (now < backoffUntil) { return; }
        if (!System.getDeviceSettings().phoneConnected) {
            backoffUntil = now + 10;
            return;
        }
        wanted = [];
        pending = w[3];
        tries++;
        reqAt = System.getTimer();
        var base = inCapital(w[0], w[1], w[2]) ? PAGES : R2;
        var url = base + w[0] + "/" + w[1] + "/" + w[2] + ".json";
        Communications.makeWebRequest(url, null,
            {:method => Communications.HTTP_REQUEST_METHOD_GET,
             :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON},
            method(:onTile));
    }

    function onTile(code as Number, data) as Void {
        var key = pending;
        pending = null;
        lastCode = code;
        if (key == null) { return; }
        var dt = System.getTimer() - reqAt;
        netSum += dt;
        netN++;
        if (dt > netMax) { netMax = dt; }
        if (code == 200 && data instanceof Dictionary && data.get("a") != null) {
            diskPut(key, data.get("a"));
            startRaster(key, data.get("a"));
            fetched++;
        } else {
            missing.put(key, Time.now().value());
            if (code != 404) { backoffUntil = Time.now().value() + 15; }
            if (missing.size() > 300) { missing = {}; }
        }
        WatchUi.requestUpdate();
    }

    // 그리기 목록: 코드 1~3 실선(펜 굵기) · 4 점선 · 10+r 고리 · 20+r 원판. 점 = (x+8)*256 + (y+8)
    function startRaster(key, ops) {
        var bmp = new Graphics.BufferedBitmap({:width => TILE, :height => TILE,
            :palette => [Graphics.COLOR_WHITE, Graphics.COLOR_BLACK]});
        var dc = bmp.getDc();
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_WHITE);
        dc.clear();
        job = [key, ops, bmp, 0];
        rastAt = System.getTimer();
        stepTimer.start(method(:step), STEP_MS, true);
    }

    function step() as Void {
        if (job == null) { stepTimer.stop(); return; }
        var ops = job[1];
        var dc = job[2].getDc();
        var i = job[3];
        var budget = STEP_PTS;
        while (i < ops.size() && budget > 0) {
            budget -= drawOp(dc, ops[i]);
            i++;
        }
        job[3] = i;
        if (i >= ops.size()) {
            stepTimer.stop();
            put(job[0], job[2]);
            job = null;
            var dt = System.getTimer() - rastAt;
            rastSum += dt;
            rastN++;
            if (dt > rastMax) { rastMax = dt; }
            WatchUi.requestUpdate();
        }
    }

    // 그린 점 수를 돌려준다
    function drawOp(dc, op) {
        var c = op[0];
        var n = op.size();
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_WHITE);
        if (c <= 3) {
            dc.setPenWidth(c);
            var px = (op[1] >> 8) - 8;
            var py = (op[1] & 255) - 8;
            for (var j = 2; j < n; j++) {
                var qx = (op[j] >> 8) - 8;
                var qy = (op[j] & 255) - 8;
                dc.drawLine(px, py, qx, qy);
                px = qx;
                py = qy;
            }
            dc.setPenWidth(1);
        } else if (c == 4) {
            for (var j = 1; j < n; j++) {
                dc.drawPoint((op[j] >> 8) - 8, (op[j] & 255) - 8);
            }
        } else {
            var r = c % 10;
            var x = (op[1] >> 8) - 8;
            var y = (op[1] & 255) - 8;
            if (c < 20) {
                dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_WHITE);
                dc.fillCircle(x, y, r);
                dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_WHITE);
                dc.drawCircle(x, y, r);
            } else {
                dc.fillCircle(x, y, r);
            }
        }
        return n;
    }

    function diskIndex(key) {
        for (var i = 0; i < disk.size(); i++) {
            if (disk[i].equals(key)) { return i; }
        }
        return -1;
    }

    function diskTouch(key) {
        var i = diskIndex(key);
        if (i >= 0) {
            disk = disk.slice(0, i).addAll(disk.slice(i + 1, null));
            disk.add(key);
            Application.Storage.setValue("idx", disk);
        }
    }

    function diskRemove(key) {
        var i = diskIndex(key);
        if (i >= 0) { disk = disk.slice(0, i).addAll(disk.slice(i + 1, null)); }
        Application.Storage.deleteValue("k" + key);
        Application.Storage.setValue("idx", disk);
    }

    function diskDropOldest() {
        var old = disk[0];
        disk = disk.slice(1, null);
        Application.Storage.deleteValue("k" + old);
    }

    // 가득 차면 오래된 것을 지우고 한 번 더 · 그래도 실패하면 저장하지 않고 넘어감(지도 표시는 계속)
    function diskPut(key, ops) {
        if (diskIndex(key) >= 0) { return; }
        while (disk.size() >= DISK_CAP) { diskDropOldest(); }
        for (var attempt = 0; attempt < 2; attempt++) {
            try {
                Application.Storage.setValue("k" + key, ops);
                disk.add(key);
                Application.Storage.setValue("idx", disk);
                return;
            } catch (e instanceof Lang.StorageFullException) {
                for (var j = 0; j < 5 && disk.size() > 0; j++) { diskDropOldest(); }
            }
        }
        Application.Storage.setValue("idx", disk);
    }

    function put(key, bmp) {
        while (order.size() >= CAP) {
            var old = order[0];
            removeKey(old);
            tiles.remove(old);
        }
        tiles.put(key, bmp);
        order.add(key);
    }

    function touch(key) {
        removeKey(key);
        order.add(key);
    }

    function removeKey(key) {
        for (var i = 0; i < order.size(); i++) {
            if (order[i].equals(key)) {
                order = order.slice(0, i).addAll(order.slice(i + 1, null));
                return;
            }
        }
    }
}
