// Inlines the named types of the --reference schemas of playground topic produce into an avro value schema, so that
// avro-tools (and enrich.js) can generate records from a single self-contained schema. The registered schemas are
// not changed: the console producer gets the value schema as is, with value.refs.
//
//   docker run --rm -v <dir>:/tmp -v <repo>/scripts/cli/src/avro-faker/inline-refs.js:/app/inline-refs.js:ro \
//     -e SCHEMA=/tmp/value_schema -e REFS=/tmp/ref_array_schema vdesabou/json-schema-faker node /app/inline-refs.js
//
// SCHEMA: the avro schema that uses the references by name, REFS: a json array of the referenced named types
// (record, enum, fixed), which can use each other. A named type is defined at its first use and used by its full
// name afterwards, as avro requires.
const fs = require('fs');

const schema = JSON.parse(fs.readFileSync(process.env.SCHEMA, 'utf8'));
const refs = JSON.parse(fs.readFileSync(process.env.REFS, 'utf8'));

const PRIMITIVES = new Set(['null', 'boolean', 'int', 'long', 'float', 'double', 'bytes', 'string']);
const NAMED = new Set(['record', 'error', 'enum', 'fixed']);

function fullName(name, namespace) {
    return name.includes('.') || !namespace ? name : `${namespace}.${name}`;
}
function namespaceOf(full) {
    const i = full.lastIndexOf('.');
    return i < 0 ? '' : full.slice(0, i);
}

const byName = new Map();
for (const ref of refs) {
    if (ref && typeof ref === 'object' && ref.name) {
        byName.set(fullName(ref.name, ref.namespace), ref);
    }
}
const defined = new Set();

function walk(s, namespace) {
    if (typeof s === 'string') {
        if (PRIMITIVES.has(s)) {
            return s;
        }
        const full = byName.has(s) ? s : fullName(s, namespace);
        if (defined.has(full)) {
            return full;
        }
        if (byName.has(full)) {
            // a reference keeps its own namespace, not the one of the place where it is used
            return walk(JSON.parse(JSON.stringify(byName.get(full))), '');
        }
        return s;
    }
    if (Array.isArray(s)) {
        return s.map((branch) => walk(branch, namespace));
    }
    if (s && typeof s === 'object') {
        const out = { ...s };
        let inner = namespace;
        if (NAMED.has(s.type) && s.name) {
            const full = fullName(s.name, s.namespace !== undefined ? s.namespace : namespace);
            defined.add(full);
            inner = namespaceOf(full);
            out.name = full.slice(inner ? inner.length + 1 : 0);
            out.namespace = inner;
        }
        if (s.type === 'record' || s.type === 'error') {
            out.fields = (s.fields || []).map((field) => ({ ...field, type: walk(field.type, inner) }));
        } else if (s.type === 'array') {
            out.items = walk(s.items, namespace);
        } else if (s.type === 'map') {
            out.values = walk(s.values, namespace);
        } else if (!NAMED.has(s.type)) {
            // {"type": "io.kdp.Address"}, {"type": {...}}, {"type": "string", "logicalType": ...}
            out.type = walk(s.type, namespace);
        }
        return out;
    }
    return s;
}

process.stdout.write(JSON.stringify(walk(schema, '')) + '\n');
