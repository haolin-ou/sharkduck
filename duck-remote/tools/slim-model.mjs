// Makes the phone's 3D duck from kissqy's full model: the same parts and skeleton, with far fewer triangles.
// node tools/slim-model.mjs <duck-visual.bin> <out.bin>
import {readFileSync, writeFileSync} from 'node:fs';
import {parseDuck} from '../app/src/main/assets/pad/pose.js';

const CELL = 0.0012; // Metres. Points closer than this, facing the same way, become one.
const FACING = 1.5;
const [source, target] = process.argv.slice(2);
const bytes = readFileSync(source);
const buffer = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.length);
const model = parseDuck(buffer);

function slim({vertices, normals, indices}) {
  const cells = new Map(), sums = [];
  const cellOf = i => {
    const p = [0, 1, 2].map(k => vertices[i * 3 + k]), n = [0, 1, 2].map(k => normals[i * 3 + k]);
    const key = [...p.map(v => Math.round(v / CELL)), ...n.map(v => Math.round(v * FACING))].join();
    if (!cells.has(key)) { cells.set(key, sums.length); sums.push([0, 0, 0, 0, 0, 0, 0]); }
    const sum = sums[cells.get(key)];
    [...p, ...n, 1].forEach((v, k) => { sum[k] += v; });
    return cells.get(key);
  };
  const moved = Array.from({length: vertices.length / 3}, (_, i) => cellOf(i));
  const seen = new Set(), triangles = [];
  for (let i = 0; i < indices.length; i += 3) {
    const t = [0, 1, 2].map(k => moved[indices[i + k]]);
    const points = t.map(v => sums[v].slice(0, 3).map(x => Math.round(x / sums[v][6] / CELL * 4)).join());
    const key = [...t].sort((a, b) => a - b).join();
    if (new Set(points).size < 3 || seen.has(key)) continue;
    seen.add(key);
    triangles.push(...t);
  }
  return {
    vertices: Float32Array.from(sums.flatMap(s => s.slice(0, 3).map(v => v / s[6]))),
    normals: Float32Array.from(sums.flatMap(s => { const n = s.slice(3, 6), l = Math.hypot(...n) || 1; return n.map(v => v / l); })),
    indices: Uint32Array.from(triangles),
  };
}
const meshes = model.meshes.map(slim);
const tail = bytes.subarray(bytes.length - model.bodies.length * 44 - model.parts.length * 36);
const out = [bytes.subarray(0, 16)];
for (const mesh of meshes) {
  const size = Buffer.alloc(8);
  size.writeUInt32LE(mesh.vertices.length / 3, 0);
  size.writeUInt32LE(mesh.indices.length / 3, 4);
  out.push(size, ...[mesh.vertices, mesh.normals, mesh.indices].map(a => Buffer.from(a.buffer)));
}
writeFileSync(target, Buffer.concat([...out, tail]));
const made = readFileSync(target);
const check = parseDuck(made.buffer.slice(made.byteOffset, made.byteOffset + made.length));
const drawn = m => m.parts.reduce((sum, part) => sum + m.meshes[part.mesh].indices.length / 3, 0);
process.stdout.write(`${bytes.length} -> ${made.length} bytes, ${drawn(model)} -> ${drawn(check)} triangles\n`);
