#!/usr/bin/env node
// Random records for a protobuf schema, one proto3 JSON line per record, for playground topic produce.
// Usage: node generate.js <schema.proto> <number of records>
// Runs in the vdesabou/protobuf-faker image, with the protobufjs and mockjs modules installed there (NODE_PATH).
//
// The records are parsed by kafka-protobuf-console-producer with protobuf JsonFormat, against the first message of
// the schema (the message Schema Registry uses), so the JSON follows the proto3 JSON mapping: int64 as strings,
// bytes in base64, maps as objects, one member per oneof, well-known types in their JSON form.
'use strict';

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const protobuf = require('protobufjs');
const Random = require('mockjs').Random;

const MAX_DEPTH = 3;          // nested messages deeper than this are left out (recursive messages)
const MAX_REPEATED = 3;       // repeated fields and maps get 0 to MAX_REPEATED elements

const [schemaArg, nbArg] = process.argv.slice(2);
if (!schemaArg) {
    console.error('usage: generate.js <schema.proto> <number of records>');
    process.exit(2);
}
let schemaFile = path.resolve(schemaArg);
const nbRecords = parseInt(nbArg || '1', 10);

// imports: next to the schema, then the --reference files of playground topic produce (PROTO_REFS_DIR, each one at
// its import path), then the google/type and confluent files bundled with Schema Registry (proto/), then the
// protobufjs package (google/protobuf/descriptor.proto…); google/protobuf/{timestamp,duration,…} are built into
// protobufjs
const includeDirs = [
    path.dirname(schemaFile),
    ...(process.env.PROTO_REFS_DIR ? [process.env.PROTO_REFS_DIR] : []),
    path.join(__dirname, 'proto'),
    path.dirname(require.resolve('protobufjs/package.json')),
];
function load(file) {
    const root = new protobuf.Root();
    root.resolvePath = (origin, target) => {
        if (path.isAbsolute(target)) {
            return target;
        }
        for (const dir of includeDirs) {
            const candidate = path.join(dir, target);
            if (fs.existsSync(candidate)) {
                return candidate;
            }
        }
        return target;
    };
    root.loadSync(file, { keepCase: true, alternateCommentMode: false, preferTrailingComment: false });
    root.resolveAll();
    return root;
}

// options do not change the records; protobufjs cannot parse some of them (lists in aggregate values, like
// [(confluent.field_meta) = { params: [{key: "precision", value: "10"}] }]): remove field options [...] and
// option statements, skipping comments and strings
function stripOptions(text) {
    let out = '';
    let i = 0;
    const skipBalanced = (start, open, close) => {
        let depth = 0;
        for (let j = start; j < text.length; j++) {
            const c = text[j];
            if (c === '"' || c === "'") {
                j = text.indexOf(c, j + 1);
                if (j < 0) {
                    return text.length;
                }
            } else if (c === open) {
                depth++;
            } else if (c === close && --depth === 0) {
                return j + 1;
            }
        }
        return text.length;
    };
    while (i < text.length) {
        const rest = text.slice(i);
        let m;
        if (rest.startsWith('//')) {
            const end = text.indexOf('\n', i);
            i = end < 0 ? text.length : end;
        } else if (rest.startsWith('/*')) {
            const end = text.indexOf('*/', i + 2);
            i = end < 0 ? text.length : end + 2;
        } else if (text[i] === '"' || text[i] === "'") {
            const end = text.indexOf(text[i], i + 1);
            out += text.slice(i, end < 0 ? text.length : end + 1);
            i = end < 0 ? text.length : end + 1;
        } else if ((m = /^(=\s*\d+\s*)\[/.exec(rest))) {
            // field options: "= 2 [ ... ]"
            out += m[1];
            i = skipBalanced(i + m[1].length, '[', ']');
        } else if ((m = /^\boption\b/.exec(rest)) && /[\s;{}]/.test(text[i - 1] || ' ')) {
            // option statement: up to its ";", skipping an aggregate value { ... }
            let j = i;
            while (j < text.length && text[j] !== ';') {
                if (text[j] === '{') {
                    j = skipBalanced(j, '{', '}');
                } else if (text[j] === '"' || text[j] === "'") {
                    j = text.indexOf(text[j], j + 1) + 1 || text.length;
                } else {
                    j++;
                }
            }
            i = j + 1;
        } else {
            out += text[i];
            i++;
        }
    }
    return out;
}

let root;
try {
    root = load(schemaFile);
} catch (e) {
    try {
        const tmpDir = fs.mkdtempSync(path.join(require('os').tmpdir(), 'protobuf-faker-'));
        const stripped = path.join(tmpDir, path.basename(schemaFile));
        fs.writeFileSync(stripped, stripOptions(fs.readFileSync(schemaFile, 'utf8')));
        root = load(stripped);
        schemaFile = stripped;
    } catch (e2) {
        console.error(`❌ cannot load the protobuf schema: ${e.message}`);
        process.exit(1);
    }
}

// the first top-level message declared in the schema file, like Schema Registry
function firstMessage(namespace) {
    for (const nested of namespace.nestedArray) {
        if (nested instanceof protobuf.Type) {
            if (nested.filename === schemaFile) {
                return nested;
            }
        } else if (nested instanceof protobuf.Namespace && !(nested instanceof protobuf.Service) && !(nested instanceof protobuf.Enum)) {
            const found = firstMessage(nested);
            if (found) {
                return found;
            }
        }
    }
    return null;
}
const message = firstMessage(root);
if (!message) {
    console.error('❌ no message found in the protobuf schema');
    process.exit(1);
}

// ---------- values ----------

function int(min, max) {
    return Random.integer(min, max);
}
function pick(values) {
    return values[int(0, values.length - 1)];
}
function base64(nbBytes) {
    return crypto.randomBytes(nbBytes).toString('base64');
}
function isoTimestamp() {
    // within the last year, second precision
    const millis = Date.now() - int(0, 365 * 24 * 3600) * 1000;
    return new Date(millis).toISOString().replace(/\.\d{3}Z$/, 'Z');
}

const COUNTRIES = ['United States', 'France', 'Germany', 'United Kingdom', 'Spain', 'Italy', 'Canada', 'Japan', 'Brazil', 'India'];
const CITIES = ['New York', 'Paris', 'Berlin', 'London', 'Madrid', 'Rome', 'Toronto', 'Tokyo', 'Sao Paulo', 'Mumbai'];
const STATES = ['CA', 'NY', 'TX', 'FL', 'WA', 'IL', 'MA', 'CO', 'OR', 'GA'];
const STREETS = ['Main Street', 'Oak Avenue', 'Pine Road', 'Maple Drive', 'Cedar Lane', 'Elm Street', 'Park Avenue'];
const CURRENCIES = ['USD', 'EUR', 'GBP', 'JPY', 'CAD'];
const COMPANIES = ['Acme Corp', 'Globex', 'Initech', 'Umbrella', 'Hooli', 'Stark Industries', 'Wayne Enterprises'];
const STATUSES = ['ACTIVE', 'INACTIVE', 'PENDING', 'COMPLETED', 'CANCELLED'];
const WORDS = ['order', 'customer', 'delivery', 'product', 'quality', 'service', 'payment', 'shipping', 'account',
    'request', 'update', 'review', 'support', 'price', 'package', 'store', 'online', 'fast', 'new', 'great', 'late',
    'early', 'damaged', 'perfect', 'please', 'call', 'before', 'after', 'with', 'the', 'and', 'for', 'was', 'is'];
const PRODUCTS = ['Laptop', 'Headphones', 'Coffee Mug', 'Running Shoes', 'Backpack', 'Desk Lamp', 'Keyboard',
    'Water Bottle', 'Sunglasses', 'Notebook', 'Phone Case', 'T-Shirt'];

function words(min, max) {
    const list = [];
    for (let i = int(min, max); i > 0; i--) {
        list.push(pick(WORDS));
    }
    return list.join(' ');
}
function sentence(min, max) {
    const text = words(min, max);
    return text.charAt(0).toUpperCase() + text.slice(1) + '.';
}

// string values picked from the field name (same idea as the avro generator), names compared without _ and case
const STRING_RULES = [
    [/e?mail/, () => `${Random.first().toLowerCase()}.${Random.last().toLowerCase()}@${pick(['example.com', 'mail.com', 'test.org'])}`],
    [/firstname|givenname/, () => Random.first()],
    [/lastname|surname|familyname/, () => Random.last()],
    [/(user|login)name|username/, () => Random.first().toLowerCase() + int(1, 999)],
    [/phone|mobile|fax/, () => `+1-${int(200, 999)}-${int(200, 999)}-${String(int(0, 9999)).padStart(4, '0')}`],
    [/uuid|guid/, () => Random.guid()],
    [/url|website|link|uri/, () => Random.url('https')],
    [/^ip(address|v4)?$/, () => Random.ip()],
    [/countrycode/, () => pick(["US", "FR", "DE", "GB", "ES", "IT", "CA", "JP", "BR", "IN"])],
    [/statecode/, () => pick(STATES)],
    [/country/, () => pick(COUNTRIES)],
    [/city|town|locality/, () => pick(CITIES)],
    [/state|province|region/, () => pick(STATES)],
    [/zip|postal/, () => String(int(10000, 99999))],
    [/street|address/, () => `${int(1, 9999)} ${pick(STREETS)}`],
    [/currency/, () => pick(CURRENCIES)],
    [/company|organization|organisation|employer/, () => pick(COMPANIES)],
    [/status/, () => pick(STATUSES)],
    [/timestamp|datetime|(created|updated|modified)(at|date|time)?$/, () => isoTimestamp()],
    [/date$|day$/, () => isoTimestamp().slice(0, 10)],
    [/time$/, () => isoTimestamp().slice(11, 19)],
    [/color|colour/, () => Random.color()],
    [/^name$|fullname|displayname/, () => Random.name()],
    [/cardnumber|creditcard|^card$|^pan$/, () => '4' + Array.from({ length: 15 }, () => int(0, 9)).join('')],
    [/iban/, () => 'FR76' + Array.from({ length: 23 }, () => int(0, 9)).join('')],
    [/product|item|sku|article/, () => pick(PRODUCTS)],
    [/description|comment|note|message|text|summary|title|reason/, () => sentence(3, 8)],
    [/code$/, () => Random.string("upper", 3) + String(int(100, 999))],
];

// id, customer_id, OwnerId, api_key…: an identifier (camelCase checked on the raw name, so that "paid" is not one)
function isIdentifier(fieldName) {
    return /^id$/i.test(fieldName) || /_(id|key)$/i.test(fieldName) || /[a-z0-9](Id|ID|Key)$/.test(fieldName);
}

function normalized(fieldName) {
    return fieldName.toLowerCase().replace(/_/g, '');
}

function stringValue(fieldName) {
    if (isIdentifier(fieldName)) {
        return Random.string('lower', 8) + String(int(0, 9999));
    }
    const name = normalized(fieldName);
    for (const [pattern, generator] of STRING_RULES) {
        if (pattern.test(name)) {
            return generator();
        }
    }
    return words(1, 2);
}

// a plain id or count field of an integer type is a sequence, like with avro
function isSequence(fieldName) {
    return /^(id|count|seq|sequence|index)$/.test(normalized(fieldName));
}

// numbers picked from the field name: [pattern, min, max, decimals]
const NUMBER_RULES = [
    [/latitude|^lat$/, -90, 90, 6],
    [/longitude|^lon$|^lng$/, -180, 180, 6],
    [/age$/, 18, 90, 0],
    [/year$/, 2000, 2030, 0],
    [/month$/, 1, 12, 0],
    [/day$/, 1, 28, 0],
    [/hours?$/, 0, 23, 0],
    [/minutes?$|seconds?$/, 0, 59, 0],
    [/percent|ratio|rate$/, 0, 100, 2],
    [/quantity|qty|count|number|size|employees/, 1, 100, 0],
    [/price|amount|total|cost|revenue|balance|salary|fee/, 1, 1000, 2],
];

function numberValue(fieldName, integer) {
    const name = normalized(fieldName);
    for (const [pattern, min, max, decimals] of NUMBER_RULES) {
        if (pattern.test(name)) {
            if (integer || decimals === 0) {
                return int(min, max);
            }
            return Number((min + Math.random() * (max - min)).toFixed(decimals));
        }
    }
    return integer ? int(0, 100000) : Random.float(0, 1000, 0, 2);
}

function scalarValue(type, fieldName, index) {
    switch (type) {
        case 'double':
        case 'float':
            return numberValue(fieldName, false);
        case 'int32':
        case 'sint32':
        case 'sfixed32':
        case 'uint32':
        case 'fixed32':
            return isSequence(fieldName) ? index : numberValue(fieldName, true);
        case 'int64':
        case 'sint64':
        case 'sfixed64':
        case 'uint64':
        case 'fixed64':
            return String(isSequence(fieldName) ? index : numberValue(fieldName, true));
        case 'bool':
            return Random.boolean();
        case 'string':
            return stringValue(fieldName);
        case 'bytes':
            return base64(int(1, 16));
        default:
            return undefined;
    }
}

// decimal unscaled value as big-endian two's complement bytes, in base64
function decimalBytes(unscaled) {
    let hex = unscaled.toString(16);
    if (hex.length % 2) {
        hex = '0' + hex;
    }
    if (parseInt(hex.slice(0, 2), 16) & 0x80) {
        hex = '00' + hex;
    }
    return Buffer.from(hex, 'hex').toString('base64');
}

// well-known types and the google/type / confluent types bundled with Schema Registry, in their JSON form
function wellKnownValue(fullName, fieldName, index) {
    switch (fullName) {
        case '.google.protobuf.Timestamp':
            return isoTimestamp();
        case '.google.protobuf.Duration':
            return `${int(0, 3600)}.${String(int(0, 999)).padStart(3, '0')}s`;
        case '.google.protobuf.DoubleValue':
        case '.google.protobuf.FloatValue':
            return scalarValue('double', fieldName, index);
        case '.google.protobuf.Int64Value':
        case '.google.protobuf.UInt64Value':
            return scalarValue('int64', fieldName, index);
        case '.google.protobuf.Int32Value':
        case '.google.protobuf.UInt32Value':
            return scalarValue('int32', fieldName, index);
        case '.google.protobuf.BoolValue':
            return scalarValue('bool', fieldName, index);
        case '.google.protobuf.StringValue':
            return scalarValue('string', fieldName, index);
        case '.google.protobuf.BytesValue':
            return scalarValue('bytes', fieldName, index);
        case '.google.protobuf.Empty':
            return {};
        case '.google.protobuf.Struct':
            return { name: pick(PRODUCTS), count: int(0, 100), enabled: Random.boolean() };
        case '.google.protobuf.Value':
            return pick([pick(WORDS), int(0, 1000), Random.boolean()]);
        case '.google.protobuf.ListValue':
            return [pick(WORDS), int(0, 1000)];
        case '.google.protobuf.FieldMask':
            return pick(['name', 'name,description', 'id,updateTime']);
        case '.google.protobuf.Any':
            // the type behind an Any must be resolvable by the producer: leave it empty
            return {};
        case '.google.type.Date':
            return { year: int(2000, 2030), month: int(1, 12), day: int(1, 28) };
        case '.google.type.TimeOfDay':
            return { hours: int(0, 23), minutes: int(0, 59), seconds: int(0, 59) };
        case '.google.type.LatLng':
            return { latitude: Random.float(-90, 89, 0, 6), longitude: Random.float(-180, 179, 0, 6) };
        case '.google.type.Money':
            return { currency_code: pick(CURRENCIES), units: String(int(0, 10000)), nanos: int(0, 99) * 10000000 };
        case '.google.type.Color':
            return { red: Random.float(0, 0, 0, 2), green: Random.float(0, 0, 0, 2), blue: Random.float(0, 0, 0, 2) };
        case '.google.type.Fraction':
            return { numerator: String(int(0, 100)), denominator: String(int(1, 100)) };
        case '.confluent.type.Decimal': {
            const scale = 2;
            return { value: decimalBytes(int(0, 9999999)), precision: 10, scale: scale };
        }
        default:
            return undefined;
    }
}

function fieldValue(field, index, depth) {
    const resolved = field.resolvedType;
    if (resolved instanceof protobuf.Enum) {
        return pick(Object.keys(resolved.values));
    }
    if (resolved instanceof protobuf.Type) {
        const known = wellKnownValue(resolved.fullName, field.name, index);
        if (known !== undefined) {
            return known;
        }
        if (depth >= MAX_DEPTH) {
            return undefined;
        }
        return messageValue(resolved, index, depth + 1);
    }
    // the name of an Item / Product / Article message is a product name, not a person name
    if (field.type === 'string' && /^(name|title)$/i.test(field.name) && /product|item|article|sku/i.test(field.parent.name)) {
        return pick(PRODUCTS);
    }
    return scalarValue(field.type, field.name, index);
}

function mapKey(keyType) {
    // map keys are always JSON strings
    switch (keyType) {
        case 'bool':
            return String(Random.boolean());
        case 'string':
            return pick(WORDS) + int(1, 99);
        default:
            return String(int(0, 1000));
    }
}

function messageValue(type, index, depth) {
    const record = {};
    // one member per real oneof (proto3 optional fields are synthetic oneofs with a single member)
    const skipped = new Set();
    for (const oneof of type.oneofsArray) {
        if (oneof.fieldsArray.length > 1) {
            const chosen = pick(oneof.fieldsArray);
            oneof.fieldsArray.forEach(f => f !== chosen && skipped.add(f));
        }
    }
    for (const field of type.fieldsArray) {
        if (skipped.has(field)) {
            continue;
        }
        if (field.map) {
            if (depth >= MAX_DEPTH && field.resolvedType instanceof protobuf.Type) {
                continue;
            }
            const value = {};
            for (let i = int(0, MAX_REPEATED); i > 0; i--) {
                const v = fieldValue(field, index, depth);
                if (v !== undefined) {
                    value[mapKey(field.keyType)] = v;
                }
            }
            record[field.name] = value;
        } else if (field.repeated) {
            const values = [];
            for (let i = int(0, MAX_REPEATED); i > 0; i--) {
                const v = fieldValue(field, index, depth);
                if (v !== undefined) {
                    values.push(v);
                }
            }
            record[field.name] = values;
        } else {
            const v = fieldValue(field, index, depth);
            if (v !== undefined) {
                record[field.name] = v;
            }
        }
    }
    return record;
}

const lines = [];
for (let index = 1; index <= nbRecords; index++) {
    lines.push(JSON.stringify(messageValue(message, index, 1)));
}
process.stdout.write(lines.join('\n') + (lines.length ? '\n' : ''));

// --record-size pads the first string of each record, but in proto3 JSON an int64, bytes, enum or Timestamp is a
// string too: give the path of the first top-level field of type string (present in every record: not in a oneof)
if (process.env.RECORD_SIZE_PATH_FILE) {
    const field = message.fieldsArray.find(f => f.type === 'string' && !f.repeated && !f.map
        && !(f.partOf && f.partOf.fieldsArray.length > 1));
    fs.writeFileSync(process.env.RECORD_SIZE_PATH_FILE, field ? JSON.stringify([field.name]) : '');
}
