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
//   docker run --rm -v $tmp_dir:/tmp/ -v enrich.js:/app/avro-enrich.js -e SCHEMA=/tmp/schema.avsc -e INPUT=/tmp/out.json vdesabou/json-schema-faker node /app/avro-enrich.js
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

// normalized field name: firstName, first_name and FIRST-NAME all give firstname
function norm(name) {
  return String(name || '').toLowerCase().replace(/[^a-z0-9]/g, '');
}

function ctx(record) {
  return norm(record);
}

// string generators, first match wins (n = normalized field name, r = normalized record name)
const STRING_RULES = [
  [/(^|_)(uuid|guid)$|uuid$|guid$/, () => faker.string.uuid()],
  [/^(firstname|givenname|forename|fname)$/, () => faker.person.firstName()],
  [/^(lastname|surname|familyname|lname)$/, () => faker.person.lastName()],
  [/^middlename$/, () => faker.person.middleName()],
  [/^(fullname|customername|personname|contactname|employeename|ownername|authorname|displayname)$/, () => faker.person.fullName()],
  [/(email|mail)(address|addr)?$/, () => faker.internet.email()],
  [/^(username|login|userid|user|nickname|handle|screenname)$/, () => faker.internet.userName()],
  [/password|passwd|pwd/, () => faker.internet.password()],
  [/phone|mobile|^tel$|telephone|^fax$|cellular/, () => faker.phone.number()],
  [/^(street|streetname|streetaddress|address|address1|addressline|addressline1|line1)$/, () => faker.location.streetAddress()],
  [/^(address2|addressline2|line2|secondaryaddress)$/, () => faker.location.secondaryAddress()],
  [/^(city|town|cityname)$|city$/, () => faker.location.city()],
  [/^(state|province|statename|county)$/, () => faker.location.state()],
  [/^(countrycode|countryiso|iso2)$/, () => faker.location.countryCode()],
  [/^(statecode|stateabbr|stateabbreviation|provincecode)$/, () => faker.location.state({ abbreviated: true })],
  [/^(country|countryname|nationality)$/, () => faker.location.country()],
  [/^(zip|zipcode|postcode|postalcode|postal)$/, () => faker.location.zipCode()],
  [/^(lat|latitude)$/, () => String(faker.location.latitude())],
  [/^(lon|lng|long|longitude)$/, () => String(faker.location.longitude())],
  [/^(timezone|tz)$/, () => faker.location.timeZone()],
  [/^(company|companyname|organization|organisation|employer|businessname|vendor|supplier|merchant|merchantname)$/, () => faker.company.name()],
  [/^(jobtitle|job|position|role)$/, () => faker.person.jobTitle()],
  [/^(department|dept)$/, () => faker.commerce.department()],
  [/^(product|productname|item|itemname|article)$/, () => faker.commerce.productName()],
  [/^(category|productcategory)$/, () => faker.commerce.department()],
  [/^(sku|productcode|itemcode|partnumber)$/, () => faker.string.alphanumeric({ length: 8, casing: 'upper' })],
  [/^(isbn)$/, () => faker.commerce.isbn()],
  [/^(currency|currencycode|ccy)$/, () => faker.finance.currencyCode()],
  [/^(iban)$/, () => faker.finance.iban()],
  [/^(bic|swift)$/, () => faker.finance.bic()],
  [/creditcard|cardnumber|^pan$/, () => faker.finance.creditCardNumber()],
  [/^(accountnumber|account|accountno|accountid)$/, () => faker.finance.accountNumber()],
  [/^(url|uri|website|homepage|link|webpage)$|url$/, () => faker.internet.url()],
  [/^(domain|domainname|hostname|host|fqdn|server)$/, () => faker.internet.domainName()],
  [/^(ip|ipaddress|ipv4|clientip|sourceip|destip|srcip|dstip)$/, () => faker.internet.ipv4()],
  [/^(ipv6)$/, () => faker.internet.ipv6()],
  [/^(mac|macaddress)$/, () => faker.internet.mac()],
  [/useragent|^browser$/, () => faker.internet.userAgent()],
  [/^(color|colour)$/, () => faker.color.human()],
  [/^(gender|sex)$/, () => faker.person.sex()],
  [/^(language|lang)$/, () => faker.helpers.arrayElement(['en', 'fr', 'de', 'es', 'it', 'pt', 'ja', 'zh'])],
  [/^(locale)$/, () => faker.helpers.arrayElement(['en_US', 'fr_FR', 'de_DE', 'es_ES', 'it_IT', 'pt_BR', 'ja_JP'])],
  [/^(version|semver)$/, () => faker.system.semver()],
  [/^(filename|file)$/, () => faker.system.fileName()],
  [/^(path|filepath|directory|dir)$/, () => faker.system.filePath()],
  [/^(mimetype|contenttype|mediatype)$/, () => faker.system.mimeType()],
  [/^(date|birthdate|dob|dateofbirth)$|date$/, () => faker.date.past({ years: 30 }).toISOString().substring(0, 10)],
  [/^(timestamp|ts|datetime|time|eventtime)$|(created|updated|deleted|modified|inserted|processed|sent|received|event|start|end|expire|expires|expiry|last|login|logout|order|purchase|transaction)(at|time|timestamp|on|date)$/, () => faker.date.recent({ days: 30 }).toISOString()],
  [/^(title|subject|headline)$/, () => faker.lorem.sentence({ min: 3, max: 6 }).replace(/\.$/, '')],
  [/description|^desc$|comment|note|message|^msg$|^text$|^body$|summary|content|review|reason|remark|details/, () => faker.lorem.sentence()],
  [/^(tag|tags|keyword|label|word)$/, () => faker.lorem.word()],
  [/^(status|state)$/, () => faker.helpers.arrayElement(['ACTIVE', 'INACTIVE', 'PENDING', 'COMPLETED', 'CANCELLED'])],
  [/^(type|kind)$/, () => faker.helpers.arrayElement(['STANDARD', 'PREMIUM', 'BASIC'])],
  [/^(brand|make|manufacturer)$/, () => faker.company.name()],
  [/^(model)$/, () => faker.vehicle.model()],
  [/^(vin)$/, () => faker.vehicle.vin()],
  [/^(animal|pet)$/, () => faker.animal.type()],
  [/(^|[a-z])(id|code|ref|reference|key|number|no)$/, () => faker.string.alphanumeric({ length: 10, casing: 'upper' })],
];

function fakeString(n, r) {
  if (n === 'name') {
    if (/product|item|article/.test(r)) return faker.commerce.productName();
    if (/company|organi[sz]ation|vendor|supplier|merchant|business|account/.test(r)) return faker.company.name();
    if (/city/.test(r)) return faker.location.city();
    if (/country/.test(r)) return faker.location.country();
    if (/department/.test(r)) return faker.commerce.department();
    return faker.person.fullName();
  }
  for (const [re, gen] of STRING_RULES) {
    if (re.test(n)) return gen();
  }
  // no hint in the name: a few words rather than a first name
  return faker.word.words({ count: { min: 1, max: 3 } });
}

// numeric generators, or undefined to keep the value of avro-tools
function fakeNumber(n, integer) {
  const num = (min, max, fractionDigits) => (integer ? faker.number.int({ min, max }) : faker.number.float({ min, max, fractionDigits }));
  if (/^(age)$/.test(n)) return num(18, 90, 0);
  if (/^(year|yearofbirth|birthyear)$|year$/.test(n)) return num(1950, 2030, 0);
  if (/^(month)$/.test(n)) return num(1, 12, 0);
  if (/^(day|dayofmonth)$/.test(n)) return num(1, 28, 0);
  if (/^(hour)$/.test(n)) return num(0, 23, 0);
  if (/^(minute|second)$/.test(n)) return num(0, 59, 0);
  // a plain id or count keeps the sequence of avro-tools (1, 2, 3…)
  if (/quantity|^qty$|.count$|^nb|^num(ber)?of|units|^items$|stock/.test(n)) return num(1, 100, 0);
  if (/price|amount|total|cost|balance|salary|fee|revenue|income|payment|spend|value$|^value|subtotal|tax|discount/.test(n)) return num(1, 10000, 2);
  if (/^(rating|stars)$/.test(n)) return num(1, 5, 1);
  if (/score/.test(n)) return num(0, 100, 1);
  if (/percent|percentage|^pct$|ratio|^rate$|probability/.test(n)) return num(0, 100, 2);
  if (/^(lat|latitude)$/.test(n)) return integer ? undefined : faker.location.latitude();
  if (/^(lon|lng|long|longitude)$/.test(n)) return integer ? undefined : faker.location.longitude();
  if (/temperature|^temp$/.test(n)) return num(-20, 45, 1);
  if (/humidity/.test(n)) return num(0, 100, 1);
  if (/weight/.test(n)) return num(1, 200, 2);
  if (/height/.test(n)) return num(50, 220, 1);
  if (/speed/.test(n)) return num(0, 200, 1);
  if (/duration|latency|elapsed/.test(n)) return num(1, 5000, 0);
  if (/(^|[a-z])(port)$/.test(n)) return num(1024, 65535, 0);
  return undefined;
}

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
