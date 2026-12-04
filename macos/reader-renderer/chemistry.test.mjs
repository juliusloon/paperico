import test from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const initialize = require("../Paperico/Resources/Chemistry/RDKit_minimal.js");
require("../Paperico/Resources/Chemistry/engine.js");
const toolkit = await initialize();
const engine = globalThis.papericoChemistry;

test("local chemical formulas retain isotopes, charge, fragments and hydrogen counts", () => {
  const examples = [
    ["CCO", "C2H6O"], ["c1ccccc1", "C6H6"], ["CC(=O)O", "C2H4O2"],
    ["O", "H2O"], ["N", "H3N"], ["[NH4+]", "H4N+"], ["[O-]C=O", "CHO2-"],
    ["[Fe+2]", "Fe2+"], ["[13CH4]", "[13C]H4"], ["[2H]O[2H]", "[2H]2O"],
    ["[Na+].[Cl-]", "ClNa"], ["[H][H]", "H2"], ["[CH3]", "CH3"], ["N#N", "N2"],
    ["C1CCCCC1", "C6H12"], ["C/C=C/C", "C4H8"], ["F[C@H](Cl)Br", "CHBrClF"],
    ["P(=O)(O)(O)O", "H3O4P"], ["B(O)(O)O", "BH3O3"], ["Cl", "ClH"]
  ];
  for (const [input, expected] of examples) {
    const actual = engine.analyze(toolkit, input);
    assert.equal(actual.formula, expected, input);
    assert.equal(actual.computable, true, input);
    assert.equal(actual.fingerprint.length, 2048);
    assert.equal(typeof actual.molecularWeight, "number");
  }
});

test("canonical identity preserves stereochemistry and isotope distinctions", () => {
  function canonical(input) { return engine.analyze(toolkit, input).canonicalSmiles; }
  assert.equal(canonical("CCO"), canonical("OCC"));
  assert.notEqual(canonical("F[C@H](Cl)Br"), canonical("F[C@@H](Cl)Br"));
  assert.notEqual(canonical("CCO"), canonical("[13CH3]CO"));
  assert.notEqual(canonical("CC(=O)[O-]"), canonical("CC(=O)O"));
});

test("variable groups remain unavailable for computed properties", () => {
  assert.equal(engine.analyze(toolkit, "*C").computable, false);
  assert.equal(engine.analyze(toolkit, "[R1]C").computable, false);
});

test("substructure matches return atom indices and reject invalid SMARTS", () => {
  assert.equal(engine.substructure(toolkit, "CCO", "CO").atoms.length, 2);
  assert.equal(engine.substructure(toolkit, "CCO", "N").atoms, undefined);
  assert.throws(() => engine.substructure(toolkit, "CCO", "[invalid"));
});
