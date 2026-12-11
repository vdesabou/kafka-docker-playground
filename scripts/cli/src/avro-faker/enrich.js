// Makes the random Avro records of 'playground topic produce' realistic.
//
// 'avro-tools random' (vdesabou/avro-tools) gives records that match the schema, but every string is a random first
// name ("email":"Dolores", "city":"Brooke", "uuid":"Freeman") and every double is between 0 and 1. This script walks
// the schema and each record (Avro JSON encoding, as printed by 'avro-tools tojson', union branches included) and
// replaces the values with faker values picked from the field name: email, phone, city, country, url, uuid, price,
// age, latitude… The structure is never changed, only leaf values: enums, booleans, bytes, fixed, dates and
// timestamps are kept as generated.
//
// A field can force its generator with a "faker" attribute, any method of https://fakerjs.dev/api/ with its arguments
// written as in the faker docs (relaxed JSON, nothing is evaluated). It works on logical types too: a number for a
// decimal (encoded for you), a date (date.recent(), date.past()…) for a date, time or timestamp:
//   {"name": "flight", "type": "string", "faker": "airline.flightNumber"}
//   {"name": "status", "type": "string", "faker": "helpers.arrayElement(['NEW', 'SHIPPED', 'DELIVERED'])"}
//   {"name": "quantity", "type": "int", "faker": "faker.number.int({ min: 1, max: 10 })"}
//   {"name": "price", "type": {"type": "bytes", "logicalType": "decimal", "precision": 15, "scale": 2}, "faker": "number.float({ min: 1, max: 5000, fractionDigits: 2 })"}
//   {"name": "last_login", "type": {"type": "long", "logicalType": "timestamp-millis"}, "faker": "date.recent({ days: 30 })"}
// An unknown method stops the script (playground topic produce then warns and sends the avro-tools values).
//
// Runs in the vdesabou/json-schema-faker image (node + @faker-js/faker 8), mounted from the repository:
//   docker run --rm -v $tmp_dir:/tmp/ -v enrich.js:/app/avro-enrich.js -v field-names.js:/app/field-names.js -e SCHEMA=/tmp/schema.avsc -e INPUT=/tmp/out.json vdesabou/json-schema-faker node /app/avro-enrich.js
const { faker } = require('@faker-js/faker');
const fs = require('fs');

const schema = JSON.parse(fs.readFileSync(process.env.SCHEMA, 'utf8'));
const lines = fs.readFileSync(process.env.INPUT, 'utf8').split('\n').filter((l) => l.trim() !== '');

const PRIMITIVES = ['null', 'boolean', 'int', 'long', 'float', 'double', 'bytes', 'string'];
const named = {};

function fullName(name, namespace) {
  if (name.includes('.') || !namespace) return name;
  return `${namespace}.${name}`;
}

// register every named type (record, enum, fixed) by full name and short name, with the namespace it inherits
function register(s, namespace) {
  if (Array.isArray(s)) {
    s.forEach((b) => register(b, namespace));
    return;
  }
  if (s === null || typeof s !== 'object') return;
  if (Array.isArray(s.type) || (s.type !== null && typeof s.type === 'object')) {
    register(s.type, namespace);
    return;
  }
  if (['record', 'error', 'enum', 'fixed'].includes(s.type) && s.name) {
    const ns = s.name.includes('.') ? s.name.substring(0, s.name.lastIndexOf('.')) : (s.namespace !== undefined ? s.namespace : namespace);
    s.__fullname = fullName(s.name, ns);
    named[s.__fullname] = s;
    named[s.name.split('.').pop()] = named[s.name.split('.').pop()] || s;
    if (s.type === 'record' || s.type === 'error') (s.fields || []).forEach((f) => register(f.type, ns));
    return;
  }
  if (s.type === 'array') register(s.items, namespace);
  if (s.type === 'map') register(s.values, namespace);
}

function resolve(s) {
  if (typeof s === 'string' && !PRIMITIVES.includes(s)) return named[s] || s;
  if (s !== null && typeof s === 'object' && !Array.isArray(s) && typeof s.type === 'object') return resolve(s.type);
  return s;
}

function typeOf(s) {
  s = resolve(s);
  if (typeof s === 'string') return s;
  if (Array.isArray(s)) return 'union';
  return s.type;
}

// the key 'avro-tools tojson' writes for a union branch: primitive name, full name of a named type, array or map
function branchKey(s) {
  s = resolve(s);
  if (typeof s === 'string') return s;
  if (s.__fullname) return s.__fullname;
  return s.type;
}

// arguments of a "faker" attribute, written as in the faker docs: { min: 1, max: 10 }, ['A', 'B'], 5
// (relaxed JSON: unquoted keys and single quotes are accepted, nothing is evaluated)
function parseArgs(text, spec) {
  if (text === undefined || text.trim() === '') return [];
  const json = text
    .replace(/'((?:[^'\\]|\\.)*)'/g, (m, s) => JSON.stringify(s.replace(/\\'/g, "'")))
    .replace(/([{,]\s*)([A-Za-z_][A-Za-z0-9_]*)\s*:/g, '$1"$2":');
  try {
    return JSON.parse(`[${json}]`);
  } catch (e) {
    throw new Error(`cannot parse the arguments of "faker": "${spec}" (${e.message})`);
  }
}

// "faker" attribute of a field: "airline.flightNumber", "faker.number.int({ min: 1, max: 10 })",
// "helpers.arrayElement(['NEW', 'SHIPPED'])"…
const fakerCalls = {};
function fakerCall(spec, fieldName) {
  if (!fakerCalls[spec]) {
    const m = String(spec).trim().match(/^(?:faker\.)?([A-Za-z0-9_.]+)\s*(?:\(([\s\S]*)\))?$/);
    const path = m ? m[1].split('.') : [];
    let owner = faker;
    for (const p of path.slice(0, -1)) owner = owner && owner[p];
    const fn = owner && owner[path[path.length - 1]];
    if (!m || typeof fn !== 'function') {
      throw new Error(`field ${fieldName}: "faker": "${spec}" is not a faker method (see https://fakerjs.dev/api/, for example "internet.email" or "number.int({ min: 1, max: 10 })")`);
    }
    fakerCalls[spec] = { fn, owner, args: parseArgs(m[2], spec) };
  }
  const c = fakerCalls[spec];
  return c.fn.apply(c.owner, c.args);
}

// value of a "faker" attribute for an Avro type: undefined when it cannot be converted (the field name rules apply)
function forcedValue(raw, t, logicalType, rs, fieldName) {
  if (raw === undefined || raw === null) return undefined;
  const isDate = raw instanceof Date;
  // airline.airport(), airline.airline()… give an object: its name
  if (!isDate && typeof raw === 'object') raw = raw.name !== undefined ? raw.name : JSON.stringify(raw);
  if (logicalType === 'decimal' && (t === 'bytes' || t === 'fixed')) {
    const num = Number(raw);
    if (Number.isNaN(num)) throw new Error(`field ${fieldName}: the "faker" attribute of a decimal must give a number, not "${raw}"`);
    return decimalBytes(num, rs.scale || 0, t === 'fixed' ? rs.size : undefined);
  }
  if (t === 'string') return isDate ? raw.toISOString() : String(raw);
  if (t === 'int' || t === 'long') {
    if (isDate) {
      const ms = raw.getTime();
      switch (logicalType) {
        case 'date': return Math.floor(ms / 86400000);
        case 'time-millis': return ms % 86400000;
        case 'time-micros': return (ms % 86400000) * 1000;
        case 'timestamp-micros':
        case 'local-timestamp-micros': return ms * 1000;
        default: return ms;
      }
    }
    const num = Number(raw);
    return Number.isNaN(num) ? undefined : Math.trunc(num);
  }
  if (t === 'float' || t === 'double') {
    const num = isDate ? raw.getTime() : Number(raw);
    return Number.isNaN(num) ? undefined : num;
  }
  return undefined;
}

// Avro JSON encoding of a decimal: the unscaled value, two's complement big-endian, one character per byte
function decimalBytes(num, scale, size) {
  let unscaled = BigInt(Math.round(num * 10 ** scale));
  const bytes = [];
  do {
    bytes.unshift(Number(unscaled & BigInt(0xff)));
    unscaled >>= BigInt(8);
  } while (!((unscaled === BigInt(0) && (bytes[0] & 0x80) === 0) || (unscaled === BigInt(-1) && (bytes[0] & 0x80) !== 0)));
  if (size !== undefined) {
    const pad = num < 0 ? 0xff : 0x00;
    while (bytes.length < size) bytes.unshift(pad);
  }
  return String.fromCharCode(...bytes);
}

const { norm, ctx, fakeString, fakeNumber } = require('./field-names');


function fake(s, value, fieldName, recordName, field) {
  const t = typeOf(s);
  const rs = resolve(s);
  if (value === null || value === undefined) return value;

  switch (t) {
    case 'union': {
      if (typeof value !== 'object') return value;
      const key = Object.keys(value)[0];
      const branch = rs.find((b) => branchKey(b) === key);
      if (branch === undefined) return value;
      return { [key]: fake(branch, value[key], fieldName, recordName, field) };
    }
    case 'record':
    case 'error': {
      if (typeof value !== 'object') return value;
      const out = {};
      for (const k of Object.keys(value)) out[k] = value[k];
      for (const f of rs.fields || []) {
        if (f.name in value) out[f.name] = fake(f.type, value[f.name], f.name, rs.name, f);
      }
      return out;
    }
    case 'array':
      return Array.isArray(value) ? value.map((v) => fake(rs.items, v, fieldName, recordName, field)) : value;
    case 'map': {
      if (typeof value !== 'object') return value;
      const out = {};
      for (const k of Object.keys(value)) out[k] = fake(rs.values, value[k], fieldName, recordName, field);
      return out;
    }
    case 'string':
    case 'int':
    case 'long':
    case 'float':
    case 'double':
    case 'bytes':
    case 'fixed': {
      const logicalType = typeof rs === 'object' ? rs.logicalType : undefined;
      if (field && field.faker) {
        const forced = forcedValue(fakerCall(field.faker, field.name), t, logicalType, rs, field.name);
        if (forced !== undefined) return forced;
      }
      // bytes and fixed (decimals included): already valid, kept
      if (t === 'bytes' || t === 'fixed') return value;
      if (t === 'string') {
        if (logicalType === 'uuid') return faker.string.uuid();
        if (logicalType) return value;
        return fakeString(norm(fieldName), ctx(recordName));
      }
      // date, time-*, timestamp-*, local-timestamp-*: keep the value of avro-tools, already a valid one
      if (logicalType) return value;
      const v = fakeNumber(norm(fieldName), t === 'int' || t === 'long');
      return v === undefined ? value : v;
    }
    default:
      // enum, boolean: already valid, kept
      return value;
  }
}

try {
  register(schema, undefined);
  const out = [];
  for (const line of lines) {
    out.push(JSON.stringify(fake(schema, JSON.parse(line), resolve(schema).name, resolve(schema).name, undefined)));
  }
  process.stdout.write(out.join('\n') + (out.length ? '\n' : ''));
} catch (e) {
  // only the message: playground topic produce shows it in its warning
  console.error(e.message);
  process.exit(1);
}
