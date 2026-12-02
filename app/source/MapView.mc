// 화면: 0=지도(북쪽 고정, 중앙=현재 위치) · 1=데이터(시간·거리·페이스·심박) · 2=진단(실기 계측)
import Toybox.Activity;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Math;
import Toybox.System;
import Toybox.UserProfile;
import Toybox.WatchUi;

class MapView extends WatchUi.View {
    const TILE = 128;
    const SUB_CX = 144;   // 우상단 원창 중심 — 기기 정의 subscreen(113,0 · 62×62)에서 계산
    const SUB_CY = 31;
    var model;
    var page = 0;

    function initialize(m) {
        View.initialize();
        model = m;
    }

    function onUpdate(dc) {
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_WHITE);
        dc.clear();
        if (page == 0) {
            drawMap(dc);
        } else if (page == 1) {
            drawData(dc);
        } else {
            drawDiag(dc);
        }
    }

    function drawMap(dc) {
        var w = dc.getWidth();
        var h = dc.getHeight();
        var z = model.zoom();
        var shift = 16 - z;
        var ox = (model.cx16 >> shift) - w / 2;   // 화면 좌상단의 월드 px
        var oy = (model.cy16 >> shift) - h / 2;
        var tx1 = (ox + w - 1) / TILE;
        var ty1 = (oy + h - 1) / TILE;
        // 움직이는 중이면 진행 방향 앞쪽 타일을 먼저 받는다(점수가 작을수록 먼저)
        var moving = model.hasFix && model.heading != null && model.speed != null && model.speed > 1.0;
        var hs = moving ? Math.sin(model.heading) : 0.0;
        var hc = moving ? Math.cos(model.heading) : 0.0;
        model.tiles.beginFrame();
        for (var tx = ox / TILE; tx <= tx1; tx++) {
            for (var ty = oy / TILE; ty <= ty1; ty++) {
                var sx = tx * TILE - ox;
                var sy = ty * TILE - oy;
                var dx = sx + TILE / 2 - w / 2;
                var dy = sy + TILE / 2 - h / 2;
                var score = dx * dx + dy * dy - ((dx * hs - dy * hc) * TILE).toNumber();
                var bmp = model.tiles.get(z, tx, ty, score);
                if (bmp != null) { dc.drawBitmap(sx, sy, bmp); }
            }
        }
        // 진행 방향으로 보이는 타일 범위를 처음 벗어나는 타일 1장 미리 받기
        // 보이는 타일이 6장 이하일 때만(캐시 10장에서 보이는 타일이 밀려나지 않게)
        var tx0 = ox / TILE;
        var ty0 = oy / TILE;
        if (moving && (tx1 - tx0 + 1) * (ty1 - ty0 + 1) <= 6) {
            for (var k = 1; k <= 24; k++) {
                var ax = (ox + w / 2 + hs * 16 * k).toNumber() / TILE;
                var ay = (oy + h / 2 - hc * 16 * k).toNumber() / TILE;
                if (ax < tx0 || ax > tx1 || ay < ty0 || ay > ty1) {
                    model.tiles.get(z, ax, ay, 1 << 20);
                    break;
                }
            }
        }
        model.tiles.pump();

        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
        dc.setPenWidth(1);
        model.trail.draw(dc, shift, ox, oy, w, h);
        drawHome(dc, shift, w, h);
        drawMarker(dc, w / 2, h / 2);
        drawScale(dc, h, z);
        drawStatus(dc, w, h, z);
    }

    // 출발점: 화면 안이면 네모 기호, 밖이면 가장자리에 그쪽을 가리키는 삼각형 + 직선 거리
    function drawHome(dc, shift, w, h) {
        if (model.homeX == null) { return; }
        var wx = model.homeX - model.cx16;
        var wy = model.homeY - model.cy16;
        var dx = wx / (1 << shift);
        var dy = wy / (1 << shift);
        var cx = w / 2;
        var cy = h / 2;
        if (dx * dx + dy * dy <= 72 * 72) {
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            dc.fillRectangle(cx + dx - 6, cy + dy - 6, 13, 13);
            dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
            dc.setPenWidth(2);
            dc.drawRectangle(cx + dx - 5, cy + dy - 5, 11, 11);
            dc.setPenWidth(1);
            dc.fillRectangle(cx + dx - 1, cy + dy - 1, 3, 3);
            return;
        }
        var d = Math.sqrt(dx * dx + dy * dy);
        var ux = dx / d;
        var uy = dy / d;
        // 가장자리 = 중심에서 가로세로 74px 사각형 · 팔각 모서리(|x|+|y| 118) 중 먼저 닿는 곳
        var ax = ux.abs();
        var ay = uy.abs();
        var t = 118.0 / (ax + ay);
        if (ax > 0.01 && 74.0 / ax < t) { t = 74.0 / ax; }
        if (ay > 0.01 && 74.0 / ay < t) { t = 74.0 / ay; }
        var px = cx + ux * t;
        var py = cy + uy * t;
        if (px > 96 && py < 80) {   // 우상단 원창 자리(렌즈 테두리가 기기 정의 62px보다 넓음)면 원창 바로 아래 오른쪽 끝
            px = cx + 74.0;
            py = 86.0;
        }
        var m = Math.sqrt(wx.toFloat() * wx + wy.toFloat() * wy) * model.metersPerPx16();
        var label = (m < 995) ? ((((m + 5) / 10).toNumber() * 10) + "m") : ((m / 1000).format("%.1f") + "k");
        var lx = (px - ux * 22).toNumber();
        var ly = (py - uy * 22).toNumber();
        var tw = dc.getTextWidthInPixels(label, Graphics.FONT_XTINY);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.fillRectangle(lx - tw / 2 - 2, ly - 8, tw + 4, 16);
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
        dc.drawText(lx, ly, Graphics.FONT_XTINY, label, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.fillPolygon(homeArrow(px, py, ux, uy, 13, 8));
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
        dc.fillPolygon(homeArrow(px, py, ux, uy, 10, 5));
    }

    // 끝(px,py)이 바깥(ux,uy)을 향하는 삼각형
    function homeArrow(px, py, ux, uy, len, half) {
        var bx = px - ux * len;
        var by = py - uy * len;
        return [[px.toNumber(), py.toNumber()],
                [(bx - uy * half).toNumber(), (by + ux * half).toNumber()],
                [(bx + uy * half).toNumber(), (by - ux * half).toNumber()]];
    }

    // 현재 위치: 진행 방향 삼각형(흰 테두리) · 방향 없으면 원
    function drawMarker(dc, cx, cy) {
        var hd = model.heading;
        if (model.hasFix && hd != null) {
            var s = Math.sin(hd);
            var c = Math.cos(hd);
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            dc.fillPolygon(arrow(cx, cy, s, c, 12, 8));
            dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
            dc.fillPolygon(arrow(cx, cy, s, c, 9, 5));
        } else {
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(cx, cy, 7);
            dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
            dc.setPenWidth(2);
            dc.drawCircle(cx, cy, 6);
            dc.fillCircle(cx, cy, 2);
        }
    }

    // 마커 좌표계(앞=-y)를 진행 방향으로 회전: x' = x cos - y sin, y' = x sin + y cos
    function arrow(cx, cy, s, c, len, half) {
        var pts = [[0, -len], [half, half], [0, half / 2], [-half, half]];
        var out = new [pts.size()];
        for (var i = 0; i < pts.size(); i++) {
            var x = pts[i][0];
            var y = pts[i][1];
            out[i] = [cx + (x * c - y * s).toNumber(), cy + (x * s + y * c).toNumber()];
        }
        return out;
    }

    function drawScale(dc, h, z) {
        var mpp = model.metersPerPx();
        var opts = [50, 100, 200, 500, 1000, 2000, 5000];
        var m = 50;
        var px = 10;
        for (var i = 0; i < opts.size(); i++) {
            var p = opts[i] / mpp;
            if (p <= 70) {
                m = opts[i];
                px = p.toNumber();
            }
        }
        var x = 30;
        var y = 42;
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.fillRectangle(x - 3, y - 15, px + 6, 20);
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
        dc.setPenWidth(2);
        dc.drawLine(x, y, x + px, y);
        dc.drawLine(x, y - 4, x, y + 1);
        dc.drawLine(x + px, y - 4, x + px, y + 1);
        var label = (m >= 1000) ? ("" + (m / 1000) + "km") : ("" + m + "m");
        dc.drawText(x, y - 17, Graphics.FONT_XTINY, label, Graphics.TEXT_JUSTIFY_LEFT);
    }

    // 속도 문자열: 자전거=km/h 한 자리, 러닝=분:초/km
    function fmtSpd(spd) {
        if (model.recorder.isBike()) { return (spd * 3.6).format("%.1f"); }
        if (spd > 0.4) {
            var spk = (1000.0 / spd).toNumber();
            return (spk / 60).format("%d") + ":" + (spk % 60).format("%02d");
        }
        return "--:--";
    }

    // 심박 존(0=존 아래, 1~5, -1=정보 없음) — 기기 사용자 프로필의 존 경계 사용
    function hrZone(hr) {
        if (hr == null) { return -1; }
        var sp = model.recorder.isBike() ? UserProfile.HR_ZONE_SPORT_BIKING : UserProfile.HR_ZONE_SPORT_RUNNING;
        var zones = UserProfile.getHeartRateZones(sp);
        if (zones == null) { return -1; }
        var z = 0;
        for (var i = 0; i < 5 && i < zones.size(); i++) {
            if (hr >= zones[i]) { z = i + 1; }
        }
        return z;
    }

    function zoneText(hr) {
        var z = hrZone(hr);
        if (hr == null || z < 0) { return "Z-"; }
        return "Z" + z + " " + hr;
    }

    // 우상단 원창: 심박 존·심박 / 현재 속도 / 평균 속도
    function drawCircle(dc, info) {
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.fillCircle(SUB_CX, SUB_CY, 31);
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
        var spd = (info != null && info.currentSpeed != null) ? info.currentSpeed : 0.0;
        var avg = (info != null && info.averageSpeed != null) ? info.averageSpeed : 0.0;
        var hr = (info != null) ? info.currentHeartRate : null;
        var c = Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER;
        dc.drawText(SUB_CX, SUB_CY - 19, Graphics.FONT_XTINY, zoneText(hr), c);
        dc.drawText(SUB_CX, SUB_CY - 1, Graphics.FONT_SMALL, fmtSpd(spd), c);
        dc.drawText(SUB_CX, SUB_CY + 19, Graphics.FONT_XTINY, "av " + fmtSpd(avg), c);
    }

    // 상태 표시(아이콘+글자): START(▶) · REC(●) · PAUSE(❚❚) — 화면 아래 가운데
    function drawState(dc, cx, y) {
        var r = model.recorder;
        var label = "START";
        var kind = 0;
        if (r.session != null) {
            if (r.isRecording()) { label = "REC"; kind = 1; } else { label = "PAUSE"; kind = 2; }
        }
        var tw = dc.getTextWidthInPixels(label, Graphics.FONT_XTINY);
        var total = 10 + 5 + tw;
        var x0 = cx - total / 2;
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.fillRectangle(x0 - 4, y - 2, total + 8, 18);
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
        drawIcon(dc, kind, x0, y + 2);
        dc.drawText(x0 + 15, y, Graphics.FONT_XTINY, label, Graphics.TEXT_JUSTIFY_LEFT);
    }

    // 10×10 아이콘: 0=재생 1=기록 점 2=일시정지 3=정지(네모) 4=폐기(X)
    function drawIcon(dc, kind, x, y) {
        if (kind == 0) {
            dc.fillPolygon([[x, y], [x, y + 10], [x + 9, y + 5]]);
        } else if (kind == 1) {
            dc.fillCircle(x + 5, y + 5, 5);
        } else if (kind == 2) {
            dc.fillRectangle(x, y, 3, 10);
            dc.fillRectangle(x + 6, y, 3, 10);
        } else if (kind == 3) {
            dc.fillRectangle(x, y, 10, 10);
        } else {
            dc.setPenWidth(2);
            dc.drawLine(x, y, x + 9, y + 9);
            dc.drawLine(x, y + 9, x + 9, y);
            dc.setPenWidth(1);
        }
    }

    // 현재 시각(시계의 12/24시간 설정을 따름) — 오른쪽 끝을 x에 맞춤
    function drawClock(dc, x, y, font) {
        var ct = System.getClockTime();
        var hr = ct.hour;
        if (!System.getDeviceSettings().is24Hour) {
            hr = hr % 12;
            if (hr == 0) { hr = 12; }
        }
        var s = hr.format("%d") + ":" + ct.min.format("%02d");
        var tw = dc.getTextWidthInPixels(s, font);
        var th = dc.getFontHeight(font);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.fillRectangle(x - tw - 3, y - th / 2, tw + 3, th);
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
        dc.drawText(x, y, font, s, Graphics.TEXT_JUSTIFY_RIGHT | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    // 위쪽(원창 왼쪽)=현재 시각 · 상태 표시 바로 위=알림(NO PHONE·GPS) 또는 기록 경과 시간
    function drawStatus(dc, w, h, z) {
        var info = Activity.getActivityInfo();
        drawCircle(dc, info);
        drawClock(dc, 98, 10, Graphics.FONT_XTINY);   // 원창 렌즈 테두리가 그림보다 넓어 x 98까지만
        var msg = null;
        if (model.upMs() < 5000) {
            msg = "(c) OpenStreetMap";   // ODbL 저작자 표시: 시작 화면 5초 + MENU 「Map data」
        } else if (!System.getDeviceSettings().phoneConnected) {
            msg = "NO PHONE";
        } else if (!model.hasFix) {
            msg = "GPS...";
        }
        if (msg == null && model.recorder.session != null && info != null && info.timerTime != null) {
            var t = info.timerTime / 1000;
            msg = (t / 3600).format("%d") + ":" + ((t % 3600) / 60).format("%02d") + ":" + (t % 60).format("%02d");
        }
        if (msg != null) {
            var bw = dc.getTextWidthInPixels(msg, Graphics.FONT_XTINY) + 10;
            if (bw < 68) { bw = 68; }
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            dc.fillRectangle(w / 2 - bw / 2, 128, bw, 16);
            dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
            dc.drawText(w / 2, 136, Graphics.FONT_XTINY, msg, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        }
        drawState(dc, w / 2, 148);
    }

    function drawData(dc) {
        var info = Activity.getActivityInfo();
        var t = 0;
        var dist = 0.0;
        var hr = null;
        if (info != null) {
            if (info.timerTime != null) { t = info.timerTime / 1000; }
            if (info.elapsedDistance != null) { dist = info.elapsedDistance; }
            hr = info.currentHeartRate;
        }
        var timeStr = (t / 3600).format("%d") + ":" + ((t % 3600) / 60).format("%02d") + ":" + (t % 60).format("%02d");
        var rows = [["TIME", timeStr], ["KM", (dist / 1000).format("%.2f")], ["HR", (hr == null) ? "--" : "" + hr]];
        var y = 10;
        for (var i = 0; i < rows.size(); i++) {
            dc.drawText(32, y, Graphics.FONT_XTINY, rows[i][0], Graphics.TEXT_JUSTIFY_LEFT);
            dc.drawText(30, y + 15, Graphics.FONT_MEDIUM, rows[i][1], Graphics.TEXT_JUSTIFY_LEFT);
            y += 45;
            if (i < 2) {
                dc.setPenWidth(1);
                dc.drawLine(30, y - 4, (i == 0) ? 104 : 146, y - 4);
            }
        }
        drawCircle(dc, info);
        drawClock(dc, 146, 118, Graphics.FONT_SMALL);   // HR 줄 오른쪽 빈자리
        drawState(dc, dc.getWidth() / 2, 148);
    }

    // 진단(라이딩 뒤 사진으로 남길 값): 경과 · 메모리 현재/최대 · 타일 받음/요청·마지막 코드
    // · 수신·그리기 평균/최대 ms · 배터리 %·시간당 감소(10분 지나야 표시)
    // 위 3줄은 원창 왼쪽이라 짧게 두고, 8줄이 들어가도록 상태 표시는 뺀다.
    function drawDiag(dc) {
        var st = System.getSystemStats();
        var tc = model.tiles;
        var up = model.upMs() / 1000;
        var rate = "--";
        if (model.bat0 != null && up >= 600) {
            rate = "-" + ((model.bat0 - st.battery) * 3600.0 / up).format("%.1f") + "%/h";
        }
        var rows = [
            "UP " + (up / 3600).format("%d") + ":" + ((up % 3600) / 60).format("%02d"),
            "PK " + (model.memPeak / 1024) + "k",
            "BAT " + st.battery.format("%.0f") + "%",
            "RATE " + rate,
            "MEM " + (st.usedMemory / 1024) + "/" + (st.totalMemory / 1024) + "k",
            "TILE " + tc.fetched + "/" + tc.tries + " c" + tc.lastCode,
            "DISK " + tc.disk.size() + " hit" + tc.diskHits,
            "NET " + avgMs(tc.netSum, tc.netN) + " mx" + tc.netMax,
            "DRAW " + avgMs(tc.rastSum, tc.rastN) + " mx" + tc.rastMax];
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
        for (var i = 0; i < rows.size(); i++) {
            dc.drawText(34, 4 + i * 16, Graphics.FONT_XTINY, rows[i], Graphics.TEXT_JUSTIFY_LEFT);
        }
        drawCircle(dc, Activity.getActivityInfo());
    }

    function avgMs(sum, n) {
        return (n == 0) ? "--" : "" + (sum / n);
    }
}
