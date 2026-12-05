const fs = require('fs');
let t = fs.readFileSync('sobjects.txt', 'utf8');
if (t.charCodeAt(0) === 0xFEFF || t.includes('\u0000')) {
  t = fs.readFileSync('sobjects.txt', 'utf16le');
}
const names = [...t.matchAll(/"name"\s*:\s*"([^"]*)"/g)].map(m => m[1]);
const filtered = names.filter(n => /Cred|Principal/i.test(n));
console.log(filtered.length ? filtered.join('\n') : 'none found, total objects: ' + names.length);
