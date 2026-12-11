// Random records for a JSON Schema, one JSON record per line, for 'playground topic produce'.
//
// Runs in the vdesabou/json-schema-faker image (json-schema-faker 0.5.6, @faker-js/faker 8), mounted over the
// generate.js baked in the image, with field-names.js of avro-faker mounted next to it:
//   docker run --rm -v $tmp_dir:/tmp/ -v generate.js:/app/generate.js -v field-names.js:/app/field-names.js \
//     -e SCHEMA=/tmp/schema.json [-e REFS=/tmp/refs.json] -e NB_MESSAGES=10 [-e NO_NULL=true] vdesabou/json-schema-faker
//
// kafka-json-schema-console-producer validates every record with the Schema Registry validator
// (json.fail.invalid.schema=true): one invalid record fails the whole produce. The schema is preprocessed before
// json-schema-faker sees it (the registered schema is not changed), to avoid what 0.5.6 gets wrong:
//   - draft-06+ numeric exclusiveMinimum / exclusiveMaximum (0.5.6 only knows the draft-04 booleans and then
//     ignores the whole range), 2020-12 prefixItems tuples, decimal multipleOf (403.03999999999996)
//   - email / hostname values with made-up top-level domains, refused by the Schema Registry validator
//   - random extra properties on objects without additionalProperties (dropped by a sink connector)
//   - Connect annotations: connect.type int8 / int16 / int32 ranges, bytes in base64, Date / Timestamp
//   - the "faker" attribute (the faker module was registered instead of its instance)
//   - --no-null: the null alternatives are removed, required fields stay (omitNulls dropped them)
//   - a custom format (format: phone) and internal #/ refs of a --reference
// Plain strings and numbers get values from the field name, like avro (field-names.js).
// if / then / else and overlapping oneOf branches can still give invalid records (no validator in the image).
const jsf = require('json-schema-faker');
const { faker } = require('@faker-js/faker');
const fs = require('fs');
const crypto = require('crypto');
const { norm, ctx, fakeString, fakeNumber } = require('./field-names');

const NO_NULL = process.env.NO_NULL === 'true';
const DAY = 86400000;

// "faker" keyword: the faker instance (so "faker": "internet.email" works), plus the generators of this script
const fakerExt = Object.create(faker);
fakerExt.kdp = {
  // a plain string from its field name, within minLength / maxLength (else a string of the right length)
  string(name, record, minLength, maxLength) {
    let v = fakeString(norm(name), ctx(record));
    const min = minLength || 0;
    const max = maxLength === null || maxLength === undefined ? Infinity : maxLength;
    if (v.length < min || v.length > max) {
      v = faker.string.alpha({ length: { min, max: Math.min(max, Math.max(min, 10)) } });
    }
    return v;
  },
  // a number from its field name, within the bounds of the schema
  number(name, integer, minimum, maximum) {
    const min = minimum === null || minimum === undefined ? undefined : minimum;
    const max = maximum === null || maximum === undefined ? undefined : maximum;
    let v = fakeNumber(norm(name), integer);
    if (v === undefined) {
      v = integer ? faker.number.int({ min: 0, max: 100000 }) : faker.number.float({ min: 0, max: 1000, fractionDigits: 2 });
    }
    if ((min !== undefined && v < min) || (max !== undefined && v > max)) {
      const lo = min !== undefined ? min : max - 1000;
      const hi = max !== undefined ? max : min + 1000;
      v = integer ? faker.number.int({ min: Math.ceil(lo), max: Math.floor(hi) }) : faker.number.float({ min: lo, max: hi, fractionDigits: 2 });
      if (!integer && ((min !== undefined && v < min) || (max !== undefined && v > max))) v = faker.number.float({ min: lo, max: hi });
    }
    return v;
  },
  // a number with a fractional part (the number branch of a oneOf that also has an integer branch)
  fraction(minimum, maximum) {
    const lo = minimum === null || minimum === undefined ? 0 : minimum;
    const hi = maximum === null || maximum === undefined ? lo + 1000 : maximum;
    for (let i = 0; i < 10; i++) {
      const v = faker.number.float({ min: lo, max: hi, fractionDigits: 2 });
      if (!Number.isInteger(v)) return v;
    }
    return lo + 0.5;
  },
  // distinct values of an enum, for an array with uniqueItems (json-schema-faker ignores maxItems then)
  sample(values, minItems, maxItems) {
    const min = Math.min(minItems || 0, values.length);
    const max = Math.min(maxItems === null || maxItems === undefined ? values.length : maxItems, values.length);
    return faker.helpers.arrayElements(values, { min, max: Math.max(min, max) });
  },
  // Connect bytes: base64
  bytes() {
    return crypto.randomBytes(faker.number.int({ min: 1, max: 16 })).toString('base64');
  },
};
jsf.extend('faker', () => fakerExt);

jsf.option({
  failOnInvalidFormat: false,
  minDateTime: new Date(Date.now() - 365 * DAY),
  maxDateTime: new Date(),
  optionalsProbability: 0.8,
});
// formats checked by the Schema Registry validator against the real top-level domain list
jsf.format('email', () => faker.internet.email());
jsf.format('idn-email', () => faker.internet.email());
jsf.format('hostname', () => faker.internet.domainName());
jsf.format('idn-hostname', () => faker.internet.domainName());
jsf.format('uuid', () => faker.string.uuid());
jsf.format('uri', () => faker.internet.url());
jsf.format('url', () => faker.internet.url());

const isObj = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
const isNullSchema = (s) => isObj(s) && s.type === 'null' && Object.keys(s).every((k) => ['type', 'title', 'description'].includes(k));
// keywords that already decide the value: no value from the field name then
const DECIDED = ['enum', 'const', 'faker', 'format', 'pattern', 'contentEncoding', 'oneOf', 'anyOf', 'allOf', 'not', '$ref', 'if'];

// type of a schema without its null alternative: ["string", "null"] gives { base: "string", nullable: true }
function baseType(o) {
  if (typeof o.type === 'string') return { base: o.type, nullable: false };
  if (Array.isArray(o.type)) {
    const others = o.type.filter((t) => t !== 'null');
    if (others.length === 1) return { base: others[0], nullable: o.type.includes('null') };
  }
  return { base: undefined, nullable: false };
}

// shallow merge of two schemas: properties merged one by one, required lists joined
function merge(a, b) {
  const out = { ...a, ...b };
  if (isObj(a.properties) || isObj(b.properties)) {
    out.properties = { ...(a.properties || {}) };
    for (const [k, v] of Object.entries(b.properties || {})) {
      out.properties[k] = isObj(out.properties[k]) && isObj(v) ? { ...out.properties[k], ...v } : v;
    }
  }
  if (Array.isArray(a.required) || Array.isArray(b.required)) {
    out.required = [...new Set([...(a.required || []), ...(b.required || [])])];
  }
  return out;
}

// if / then / else on one property with a const or enum ("if": {"properties": {"kind": {"const": "a"}}}): two
// variants, the property set to the value with "then", or to the other values of its enum with "else"
function splitIfThenElse(s) {
  if (!isObj(s.if) || !isObj(s.if.properties) || Object.keys(s.if.properties).length !== 1 || !isObj(s.properties)) {
    return undefined;
  }
  const [key] = Object.keys(s.if.properties);
  const cond = s.if.properties[key];
  const values = isObj(cond) ? (cond.const !== undefined ? [cond.const] : cond.enum) : undefined;
  const all = isObj(s.properties[key]) ? s.properties[key].enum : undefined;
  if (!Array.isArray(values) || !Array.isArray(all)) return undefined;
  const others = all.filter((v) => !values.some((x) => JSON.stringify(x) === JSON.stringify(v)));
  const { if: _if, then: thenS, else: elseS, ...base } = s;
  const variant = (enumValues, branch) => {
    const merged = merge(base, { properties: { [key]: { enum: enumValues } } });
    return isObj(branch) ? merge(merged, branch) : merged;
  };
  const variants = [variant(values, thenS)];
  if (others.length) variants.push(variant(others, elseS));
  if (variants.length === 1) return variants[0];
  // definitions stay at the same level: "#/definitions/…" refs are resolved from the root
  const out = { anyOf: variants };
  for (const k of ['definitions', '$defs']) {
    if (base[k] !== undefined) out[k] = base[k];
  }
  return out;
}

function prep(s, name, record) {
  if (Array.isArray(s)) return s.map((x) => prep(x, name, record));
  if (!isObj(s)) return s;
  const split = splitIfThenElse(s);
  if (split) return prep(split, name, record);
  const o = {};
  for (const [k, v] of Object.entries(s)) {
    if ((k === 'properties' || k === 'patternProperties') && isObj(v)) {
      o[k] = Object.fromEntries(Object.entries(v).map(([pk, pv]) => [pk, prep(pv, pk, s.title || name)]));
    } else if (k === 'const' || k === 'enum' || k === 'default' || k === 'examples' || k === 'faker') {
      o[k] = v;
    } else if (['items', 'additionalProperties', 'prefixItems', 'additionalItems', 'contains'].includes(k)) {
      o[k] = prep(v, name, record);
    } else {
      o[k] = prep(v);
    }
  }

  // draft-06+ numeric exclusive bounds
  const step = o.type === 'integer' ? 1 : (o.multipleOf || 1e-6);
  if (typeof o.exclusiveMinimum === 'number') {
    const m = o.exclusiveMinimum + step;
    o.minimum = o.minimum === undefined ? m : Math.max(o.minimum, m);
    delete o.exclusiveMinimum;
  }
  if (typeof o.exclusiveMaximum === 'number') {
    const m = o.exclusiveMaximum - step;
    o.maximum = o.maximum === undefined ? m : Math.min(o.maximum, m);
    delete o.exclusiveMaximum;
  }

  // decimal multipleOf: faker rounds where json-schema-faker gives 403.03999999999996
  if (o.type === 'number' && typeof o.multipleOf === 'number' && !Number.isInteger(o.multipleOf) && o.faker === undefined) {
    const min = o.minimum !== undefined ? o.minimum : (o.maximum !== undefined ? o.maximum - 1000 : 0);
    const max = o.maximum !== undefined ? o.maximum : min + 1000;
    o.faker = { 'number.float': [{ min: Math.ceil(min / o.multipleOf) * o.multipleOf, max, multipleOf: o.multipleOf }] };
  }

  // objects without additionalProperties: generated closed (the registered schema stays open), and a value for the
  // required properties that are not declared
  if ((o.type === 'object' || isObj(o.properties)) && o.additionalProperties === undefined && o.patternProperties === undefined && o.minProperties === undefined) {
    o.additionalProperties = false;
  }
  if (Array.isArray(o.required) && o.additionalProperties === false) {
    o.properties = o.properties || {};
    for (const r of o.required) {
      if (!(r in o.properties)) o.properties[r] = { type: 'string' };
    }
  }

  // uniqueItems with an enum (or const) for the items: a sample of distinct values within minItems / maxItems
  if (o.type === 'array' && o.uniqueItems === true && isObj(o.items) && o.faker === undefined) {
    const values = Array.isArray(o.items.enum) ? o.items.enum : (o.items.const !== undefined ? [o.items.const] : undefined);
    if (values) o.faker = { 'kdp.sample': [values, o.minItems, o.maxItems] };
  }

  // 2020-12 tuples
  if (Array.isArray(o.prefixItems)) {
    const rest = o.items;
    o.items = o.prefixItems;
    if (rest === false) o.additionalItems = false;
    else if (isObj(rest)) o.additionalItems = rest;
    delete o.prefixItems;
  }

  // Connect annotations: integer ranges and logical types
  const ct = o['connect.type'];
  if (o.type === 'integer' && o.minimum === undefined && o.maximum === undefined && o.faker === undefined) {
    if (o.title === 'org.apache.kafka.connect.data.Timestamp') {
      o.minimum = Date.now() - 365 * DAY;
      o.maximum = Date.now();
    } else if (o.title === 'org.apache.kafka.connect.data.Date') {
      const d = Math.floor(Date.now() / DAY);
      o.minimum = d - 365;
      o.maximum = d;
    } else if (o.title === 'org.apache.kafka.connect.data.Time') {
      o.minimum = 0;
      o.maximum = DAY - 1;
    } else if (ct === 'int8') {
      o.minimum = -128;
      o.maximum = 127;
    } else if (ct === 'int16') {
      o.minimum = -32768;
      o.maximum = 32767;
    } else if (ct === 'int32') {
      o.minimum = -2147483648;
      o.maximum = 2147483647;
    }
  }
  if (ct === 'bytes' && o.type === 'string' && o.faker === undefined && !o.pattern) {
    o.faker = { 'kdp.bytes': [] };
  }

  // --no-null: drop the null alternatives, the field stays (omitNulls removed required nullable fields)
  if (NO_NULL) {
    if (Array.isArray(o.type) && o.type.length > 1) {
      o.type = o.type.filter((t) => t !== 'null');
      if (o.type.length === 1) o.type = o.type[0];
    }
    for (const c of ['oneOf', 'anyOf']) {
      if (Array.isArray(o[c]) && o[c].length > 1) {
        const keep = o[c].filter((b) => !isNullSchema(b));
        if (keep.length) o[c] = keep;
      }
    }
    if (Array.isArray(o.enum) && o.enum.length > 1) {
      const keep = o.enum.filter((e) => e !== null);
      if (keep.length) o.enum = keep;
    }
  }

  // oneOf: a branch whose values all match another branch can never give a valid record (a null matches
  // { "type": "null" } and {}, an integer matches "integer" and "number"): generate from the wider branch only, without
  // the values of the narrower one
  if (Array.isArray(o.oneOf)) {
    const isEmpty = (b) => isObj(b) && Object.keys(b).length === 0;
    const isPlain = (b, t) => isObj(b) && b.type === t && Object.keys(b).every((k) => ['type', 'title', 'description'].includes(k));
    let branches = o.oneOf;
    if (branches.some(isNullSchema) && branches.some(isEmpty)) {
      branches = branches.filter((b) => !isNullSchema(b)).map((b) => (isEmpty(b) ? { type: ['string', 'number', 'boolean', 'object', 'array'] } : b));
    }
    if (branches.some((b) => isPlain(b, 'integer')) && branches.some((b) => isObj(b) && b.type === 'number' && b.multipleOf === undefined)) {
      branches = branches.filter((b) => !isPlain(b, 'integer')).map((b) => (isObj(b) && b.type === 'number' && b.multipleOf === undefined ? { ...b, faker: { 'kdp.fraction': [b.minimum, b.maximum] } } : b));
    }
    o.oneOf = branches;
  }

  // a nullable field written as a combinator, { "oneOf": [{ "type": "null" }, { "type": "string" }] } (Connect
  // writes them so): one nullable schema, so that it gets values from the field name too
  for (const c of ['oneOf', 'anyOf']) {
    if (Array.isArray(o[c]) && o[c].length <= 2) {
      const nulls = o[c].filter(isNullSchema);
      const others = o[c].filter((b) => !isNullSchema(b));
      const simple = others.length === 1 && isObj(others[0]) && typeof others[0].type === 'string' && others[0].type !== 'null'
        && !['oneOf', 'anyOf', 'allOf', 'not', '$ref', 'if'].some((k) => others[0][k] !== undefined);
      if (simple && Object.keys(o).every((k) => [c, 'title', 'description', 'default', 'connect.index', 'connect.type'].includes(k) || k === 'type')) {
        const { [c]: _c, ...rest } = o;
        const branch = others[0];
        Object.keys(o).forEach((k) => delete o[k]);
        Object.assign(o, rest, branch, { type: nulls.length ? [branch.type, 'null'] : branch.type });
        if (o.type === 'object' && o.additionalProperties === undefined && o.patternProperties === undefined) o.additionalProperties = false;
        break;
      }
    }
  }

  // dependentRequired (2019-09) / dependencies with an array (draft-07): the dependent properties are generated
  // every time, so that they are there when the property that needs them is
  for (const k of ['dependentRequired', 'dependencies']) {
    if (isObj(o[k])) {
      for (const deps of Object.values(o[k])) {
        if (Array.isArray(deps)) o.required = [...new Set([...(o.required || []), ...deps])];
      }
    }
  }

  // values from the field name, for plain strings and numbers (a "faker" attribute, a format, a pattern, an enum…
  // decide themselves)
  const ctNumberOrString = ['int8', 'int16', 'int32', 'int64', 'float32', 'float64', 'string'];
  if (name !== undefined && !DECIDED.some((k) => o[k] !== undefined) && (ct === undefined || ctNumberOrString.includes(ct))) {
    const { base, nullable } = baseType(o);
    let gen;
    if (base === 'string') {
      gen = { 'kdp.string': [name, record || '', o.minLength, o.maxLength] };
    } else if ((base === 'number' || base === 'integer') && o.multipleOf === undefined) {
      gen = { 'kdp.number': [name, base === 'integer', o.minimum, o.maximum] };
    }
    if (gen && !nullable) {
      o.faker = gen;
    } else if (gen) {
      // a "faker" value of null makes json-schema-faker fall back to its own value: null is a branch (1 out of 4)
      const value = { ...o, type: base, faker: gen };
      return { anyOf: [{ type: 'null' }, value, value, value] };
    }
  }
  return o;
}

// inline the internal "#/..." refs of a referenced schema (json-schema-faker resolves "#" against the root schema)
function inlineLocal(root, s, depth = 0) {
  if (Array.isArray(s)) return s.map((x) => inlineLocal(root, x, depth));
  if (!isObj(s)) return s;
  if (typeof s.$ref === 'string' && s.$ref.startsWith('#/') && depth < 5) {
    const target = s.$ref.slice(2).split('/').reduce((a, p) => (a ? a[p.replace(/~1/g, '/').replace(/~0/g, '~')] : undefined), root);
    if (target !== undefined) {
      const { $ref, ...rest } = s;
      return inlineLocal(root, { ...target, ...rest }, depth + 1);
    }
  }
  return Object.fromEntries(Object.entries(s).map(([k, v]) => [k, inlineLocal(root, v, depth)]));
}

try {
  const n = JSON.parse(process.env.NB_MESSAGES);
  const schema = prep(JSON.parse(fs.readFileSync(process.env.SCHEMA, 'utf8')));
  const refs = process.env.REFS ? JSON.parse(fs.readFileSync(process.env.REFS, 'utf8')).map((r) => prep(inlineLocal(r, r))) : undefined;
  const lines = [];
  for (let i = 0; i < n; i++) {
    // JSON.stringify only: jsonminify turned 123 / true / null into an empty line
    lines.push(JSON.stringify(refs ? jsf.generate(schema, refs) : jsf.generate(schema)));
  }
  // all or nothing: no partial output when a record cannot be generated
  process.stdout.write(lines.join('\n') + (lines.length ? '\n' : ''));

  // --record-size pads the first string of each record: give the first top-level property that is a plain string
  // (a format, a pattern, an enum or a maxLength would reject the padding); none: the CLI keeps its own choice
  if (process.env.RECORD_SIZE_PATH_FILE) {
    const raw = JSON.parse(fs.readFileSync(process.env.SCHEMA, 'utf8'));
    const plain = (ps) => {
      if (!isObj(ps)) return false;
      const branches = Array.isArray(ps.oneOf) ? ps.oneOf : (Array.isArray(ps.anyOf) ? ps.anyOf : [ps]);
      const strings = branches.filter((b) => !isNullSchema(b));
      return strings.length === 1 && isObj(strings[0])
        && (strings[0].type === 'string' || (Array.isArray(strings[0].type) && strings[0].type.includes('string')))
        && !['format', 'pattern', 'enum', 'const', 'maxLength', 'contentEncoding', 'connect.type'].some((k) => strings[0][k] !== undefined || ps[k] !== undefined);
    };
    const found = isObj(raw.properties) ? Object.keys(raw.properties).find((k) => plain(raw.properties[k])) : undefined;
    if (found !== undefined) fs.writeFileSync(process.env.RECORD_SIZE_PATH_FILE, JSON.stringify([found]));
  }
} catch (e) {
  console.error(`❌ json-schema-faker could not generate records: ${String(e.message).split("\n")[0]}`);
  process.exit(1);
}
