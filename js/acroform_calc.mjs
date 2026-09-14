// acroform_calc.mjs
// Executes an AcroForm's own Calculate JavaScript against supplied field values.
//
// The sheet's field /AA /C actions call document-level helper functions
// (defined in the catalog's /Names /JavaScript name tree) which read and write
// other fields through the Acrobat `this.getField(name)` object model. This
// runner provides a minimal Acrobat shim, evaluates the document script once,
// then replays the /CO calculation order until the values reach a fixed point.
//
// Input  (stdin, JSON):
//   {
//     "docjs":  "<document-level JavaScript>",
//     "calcs":  { "<field>": "<Calculate script>", ... },
//     "co":     [ "<field>", ... ],
//     "fields": { "<field>": "<value>", ... }
//   }
//
// Output (stdout, JSON):
//   { "fields": { "<field>": "<value>", ... }, "passes": N }

import { readFileSync } from "node:fs";
import vm from "node:vm";

const input = JSON.parse(readFileSync(0, "utf8"));
const values = Object.assign({}, input.fields || {});
const calcs = input.calcs || {};
const co = input.co || [];
const docjs = input.docjs || "";

const proxies = Object.create(null);
function makeField(name) {
  return new Proxy(
    { name: name },
    {
      get(target, prop) {
        if (prop === "value") return values[name] ?? "";
        if (prop === "name") return name;
        if (prop === "defaultValue") return "";
        if (prop === "type") return "text";
        if (prop === "readonly" || prop === "required" || prop === "hidden")
          return false;
        if (prop === "numPages") return 1;
        return target[prop];
      },
      set(target, prop, v) {
        if (prop === "value") {
          values[name] = v ?? "";
          return true;
        }
        target[prop] = v;
        return true;
      },
    },
  );
}
function getField(name) {
  if (name == null) return null;
  if (!proxies[name]) proxies[name] = makeField(String(name));
  return proxies[name];
}

// no-op Acrobat built-in helpers (formatting/keystroke only)
const noop = () => undefined;
const passthrough = (x) => x;

const sandbox = {
  getField,
  console,
  Math,
  parseInt,
  parseFloat,
  isNaN,
  isFinite,
  String,
  Number,
  Boolean,
  Array,
  Object,
  RegExp,
  Date,
  JSON,
  event: {},
  AFNumber_Keystroke: noop,
  AFNumber_Format: noop,
  AFPercent_Keystroke: noop,
  AFPercent_Format: noop,
  AFSimple: passthrough,
  AFMakeNumber: passthrough,
  AFPercent: passthrough,
  AFDate_Keystroke: noop,
  AFDate_Format: noop,
  AFTime_Keystroke: noop,
  AFTime_Format: noop,
  AFSpecial_Keystroke: noop,
  AFSpecial_Format: noop,
  AFMergeChange: passthrough,
  app: { alert: noop, beep: noop },
};
sandbox.globalThis = sandbox;

const context = vm.createContext(sandbox);

try {
  vm.runInContext(docjs, context, { filename: "acroform-doc.js" });
} catch (err) {
  process.stderr.write("acroform_calc: document script error: " + err.message + "\n");
}

function runCalc(name) {
  const src = calcs[name];
  if (!src) return;
  const ev = { target: { name: name }, value: values[name] ?? "" };
  sandbox.event = ev;
  try {
    vm.runInContext(src, context, { filename: "calc:" + name });
  } catch (err) {
    process.stderr.write(
      "acroform_calc: calc '" + name + "' error: " + err.message + "\n",
    );
  }
  if (ev.value !== values[name] && ev.value !== undefined) {
    values[name] = ev.value;
  }
}

let passes = 0;
let changed = true;
while (changed && passes < 10) {
  changed = false;
  passes += 1;
  const snapshot = JSON.stringify(values);
  for (const name of co) runCalc(name);
  changed = JSON.stringify(values) !== snapshot;
}

process.stdout.write(JSON.stringify({ fields: values, passes: passes }));
