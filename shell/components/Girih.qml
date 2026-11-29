import QtQuick

// A girih: the Persian star-and-cross lattice (an eight-point khatam in
// every cell, joined tip to tip). Drawn once per size on a canvas, faint,
// with a soft glow at the center; whoever uses it moves it as a whole.
Canvas {
    id: root
    property color ink: "white"
    property color glow: "white"
    property color base: "black"
    property real cell: 132
    property real line: 1.25

    renderStrategy: Canvas.Cooperative
    onInkChanged: requestPaint()
    onGlowChanged: requestPaint()
    onBaseChanged: requestPaint()
    onWidthChanged: requestPaint()
    onHeightChanged: requestPaint()

    function star(ctx, cx, cy, R) {
        // {8/2}: two squares, one turned 45 degrees; outline of their union.
        const r = R * Math.cos(Math.PI / 4) / Math.cos(Math.PI / 8);
        ctx.beginPath();
        for (let i = 0; i < 16; i++) {
            const a = i * Math.PI / 8 - Math.PI / 2;
            const d = i % 2 === 0 ? R : r;
            const x = cx + Math.cos(a) * d;
            const y = cy + Math.sin(a) * d;
            if (i === 0) ctx.moveTo(x, y); else ctx.lineTo(x, y);
        }
        ctx.closePath();
        ctx.stroke();
    }

    onPaint: {
        const ctx = getContext("2d");
        ctx.reset();
        const w = width, h = height, s = cell, R = s * 0.34;
        ctx.lineWidth = line;
        ctx.lineJoin = "round";

        // The lattice fades out from the center: a radial alpha ramp.
        const cx0 = w / 2, cy0 = h / 2, far = Math.hypot(cx0, cy0);
        const cols = Math.ceil(w / s) + 1, rows = Math.ceil(h / s) + 1;
        const ox = (w - (cols - 1) * s) / 2, oy = (h - (rows - 1) * s) / 2;
        for (let j = 0; j < rows; j++) {
            for (let i = 0; i < cols; i++) {
                const cx = ox + i * s, cy = oy + j * s;
                const t = 1 - Math.min(1, Math.hypot(cx - cx0, cy - cy0) / far);
                const a = 0.05 + 0.22 * t * t;
                ctx.strokeStyle = Qt.rgba(ink.r, ink.g, ink.b, a);
                star(ctx, cx, cy, R);
                // Tip to tip along the axes, and the diagonal tips to the
                // cell corners, where four of them meet in a small cross.
                ctx.beginPath();
                ctx.moveTo(cx + R, cy); ctx.lineTo(cx + s - R, cy);
                ctx.moveTo(cx, cy + R); ctx.lineTo(cx, cy + s - R);
                const d = R / Math.SQRT2;
                for (const [sx, sy] of [[1, 1], [-1, 1], [1, -1], [-1, -1]]) {
                    ctx.moveTo(cx + sx * d, cy + sy * d);
                    ctx.lineTo(cx + sx * s / 2, cy + sy * s / 2);
                }
                ctx.stroke();
            }
        }

        // A soft turquoise light behind the clock.
        const g = ctx.createRadialGradient(cx0, cy0 * 0.92, 0, cx0, cy0 * 0.92, Math.min(w, h) * 0.55);
        g.addColorStop(0, Qt.rgba(glow.r, glow.g, glow.b, 0.16));
        g.addColorStop(1, Qt.rgba(glow.r, glow.g, glow.b, 0));
        ctx.fillStyle = g;
        ctx.fillRect(0, 0, w, h);
    }
}
