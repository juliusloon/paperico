/* Chemical calculations run locally against RDKit MinimalLib 2026.09.3. */
(function () {
  "use strict";

  const symbols = ("* H He Li Be B C N O F Ne Na Mg Al Si P S Cl Ar K Ca Sc Ti V Cr Mn Fe Co Ni Cu Zn " +
    "Ga Ge As Se Br Kr Rb Sr Y Zr Nb Mo Tc Ru Rh Pd Ag Cd In Sn Sb Te I Xe Cs Ba La Ce Pr Nd Pm Sm Eu Gd " +
    "Tb Dy Ho Er Tm Yb Lu Hf Ta W Re Os Ir Pt Au Hg Tl Pb Bi Po At Rn Fr Ra Ac Th Pa U Np Pu Am Cm Bk Cf " +
    "Es Fm Md No Lr Rf Db Sg Bh Hs Mt Ds Rg Cn Nh Fl Mc Lv Ts Og").split(" ");

  // Count the sanitized graph and its RDKit-assigned hydrogens, preserving isotopes and charge.
  function molecularFormula(graph) {
    const defaults = graph.defaults.atom;
    const counts = new Map();
    let charge = 0;
    for (const raw of graph.molecules[0].atoms) {
      const atom = { ...defaults, ...raw };
      if (atom.z === 0) return null;
      const symbol = symbols[atom.z];
      if (!symbol) throw new Error("Unsupported atomic number");
      const label = atom.isotope ? `[${atom.isotope}${symbol}]` : symbol;
      const entry = counts.get(label) || { symbol, isotope: atom.isotope, count: 0 };
      entry.count += 1;
      counts.set(label, entry);
      if (atom.impHs) {
        const hydrogen = counts.get("H") || { symbol: "H", isotope: 0, count: 0 };
        hydrogen.count += atom.impHs;
        counts.set("H", hydrogen);
      }
      charge += atom.chg;
    }
    const hasCarbon = [...counts.values()].some(entry => entry.symbol === "C");
    function rank(symbol) {
      if (hasCarbon && symbol === "C") return "0";
      if (hasCarbon && symbol === "H") return "1";
      return "2" + symbol;
    }
    const entries = [...counts.entries()].sort((left, right) => {
      const order = rank(left[1].symbol).localeCompare(rank(right[1].symbol));
      return order || left[1].isotope - right[1].isotope;
    });
    let formula = entries.map(([label, entry]) => label + (entry.count > 1 ? entry.count : "")).join("");
    if (charge) formula += (Math.abs(charge) > 1 ? Math.abs(charge) : "") + (charge > 0 ? "+" : "-");
    return formula;
  }

  function analyze(toolkit, input) {
    const molecule = toolkit.get_mol(input);
    if (!molecule) return { computable: false, reason: "结构含未展开基团或无法解析。", version: toolkit.version() };
    try {
      const graph = JSON.parse(molecule.get_json());
      const formula = molecularFormula(graph);
      if (!formula) return { computable: false, reason: "结构含未定义的变量原子。", version: toolkit.version() };
      const descriptors = JSON.parse(molecule.get_descriptors());
      return {
        computable: true,
        version: toolkit.version(),
        canonicalSmiles: molecule.get_smiles(),
        formula,
        molecularWeight: descriptors.amw,
        exactMass: descriptors.exactmw,
        unspecifiedStereoCenters: descriptors.NumUnspecifiedAtomStereoCenters || 0,
        fingerprint: molecule.get_morgan_fp(JSON.stringify({ radius: 2, nBits: 2048 })),
        molBlock: molecule.get_molblock(),
        svg: molecule.get_svg(420, 280)
      };
    } finally {
      molecule.delete();
    }
  }

  function substructure(toolkit, input, query) {
    const molecule = toolkit.get_mol(input);
    const pattern = toolkit.get_qmol(query);
    if (!molecule || !pattern) {
      molecule?.delete();
      pattern?.delete();
      throw new Error("结构或子结构查询无效。");
    }
    try {
      return JSON.parse(molecule.get_substruct_match(pattern));
    } finally {
      molecule.delete();
      pattern.delete();
    }
  }

  globalThis.papericoChemistry = { analyze, substructure };
})();
