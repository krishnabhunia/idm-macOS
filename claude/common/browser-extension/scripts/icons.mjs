// Draws the icon: a white arrow into a tray on a rounded square. Node has no canvas, so each pixel is worked out from
// distances and written as a PNG file by hand.

import { crc32, deflateSync } from "node:zlib";

const ACCENT = [0x0b, 0x6b, 0x5d];

/** Lines of the arrow and the tray, in a square of 24 by 24. */
const LINES = [[12, 5, 12, 14.5], [7.8, 10.5, 12, 14.7], [16.2, 10.5, 12, 14.7], [5, 14.5, 5, 18.5], [5, 18.5, 19, 18.5], [19, 18.5, 19, 14.5]];

function distanceToLine(x, y, [x1, y1, x2, y2]) {
  const [dx, dy] = [x2 - x1, y2 - y1];
  const along = Math.max(0, Math.min(1, ((x - x1) * dx + (y - y1) * dy) / (dx * dx + dy * dy)));
  return Math.hypot(x - x1 - along * dx, y - y1 - along * dy);
}

/** Negative inside a square of 24 with rounded corners. */
function distanceToEdge(x, y, radius = 5.5) {
  const [dx, dy] = [Math.abs(x - 12) - 12 + radius, Math.abs(y - 12) - 12 + radius];
  return Math.hypot(Math.max(dx, 0), Math.max(dy, 0)) + Math.min(Math.max(dx, dy), 0) - radius;
}

function chunk(name, data) {
  const body = Buffer.concat([Buffer.from(name, "latin1"), data]);
  const [length, sum] = [Buffer.alloc(4), Buffer.alloc(4)];
  length.writeUInt32BE(data.length);
  sum.writeUInt32BE(crc32(body));
  return Buffer.concat([length, body, sum]);
}

export function icon(size) {
  const pixel = 24 / size;
  const strength = (distance) => Math.max(0, Math.min(1, 0.5 - distance / pixel)); // Soft edges, one pixel wide.
  const halfLine = size <= 16 ? 1.3 : 1.05;
  const rows = Buffer.alloc(size * (1 + size * 4));
  for (let row = 0; row < size; row++) {
    for (let column = 0; column < size; column++) {
      const [x, y] = [(column + 0.5) * pixel, (row + 0.5) * pixel];
      const white = strength(Math.min(...LINES.map((line) => distanceToLine(x, y, line))) - halfLine);
      const at = row * (1 + size * 4) + 1 + column * 4;
      ACCENT.forEach((value, index) => { rows[at + index] = Math.round(value + (255 - value) * white); });
      rows[at + 3] = Math.round(255 * strength(distanceToEdge(x, y)));
    }
  }
  const header = Buffer.alloc(13);
  header.writeUInt32BE(size, 0);
  header.writeUInt32BE(size, 4);
  header.set([8, 6], 8); // 8 bits for each of red, green, blue and transparency.
  return Buffer.concat([Buffer.from("\x89PNG\r\n\x1a\n", "latin1"), chunk("IHDR", header), chunk("IDAT", deflateSync(rows)), chunk("IEND", Buffer.alloc(0))]);
}
