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

  const KNOWN_SALTS_AND_SOLVENTS = new Set([
    "Br", "Cl", "F", "I", "[Br-]", "[Cl-]", "[F-]", "[I-]",
    "[Na+]", "[K+]", "[Li+]", "[Ca+2]", "[Mg+2]", "[Zn+2]", "[NH4+]",
    "O", "CO", "CCO", "CC(C)O", "CC(=O)O", "CC(=O)[O-]", "O=C([O-])C(F)(F)F",
    "O=C(O)C(F)(F)F", "CCN(CC)CC", "CC[NH+](CC)CC", "CS(C)=O", "C1CCOC1",
    "Cc1ccccc1", "c1ccccc1", "CC#N", "CN(C)C=O", "ClCCl", "ClC(Cl)Cl",
    "O=S(=O)(O)O", "O=S(=O)([O-])O", "O=P(O)(O)O", "O=[N+]([O-])[O-]",
    "FB(F)(F)[F-]", "F[P-](F)(F)(F)(F)F", "CC(=O)OC(C)=O", "CCOC(C)=O",
    "CN1CCCC1=O", "O=C(O)C(=O)O", "O=C(O)/C=C/C(=O)O", "O=C(O)/C=C\\C(=O)O",
    "Cc1ccc(S(=O)(=O)O)cc1", "CS(=O)(=O)O", "O=S(=O)(O)C(F)(F)F"
  ]);

  function isToolkit(candidate) {
    return Boolean(candidate && typeof candidate.get_mol === "function" && typeof candidate.version === "function");
  }

  function resolveToolkitAndArgs(rawArgs) {
    if (isToolkit(rawArgs[0])) {
      return { toolkit: rawArgs[0], args: Array.prototype.slice.call(rawArgs, 1) };
    }
    const fallback = globalThis.rdkit || (typeof window !== "undefined" ? window.rdkit : null);
    if (!isToolkit(fallback)) {
      throw new Error("RDKit toolkit is not initialized.");
    }
    return { toolkit: fallback, args: Array.prototype.slice.call(rawArgs) };
  }

  function hasPlaceholderText(input) {
    if (typeof input !== "string" || !input) return false;
    return /\[R(?![abefghnu]\b)[0-9'α-ωΑ-Ωa-zA-Z_-]*\]/.test(input) || /(?:^|[^A-Za-z0-9])\*/.test(input);
  }

  function safeInchiAndKey(toolkit, molecule) {
    let inchi = null;
    let inchiKey = null;
    try {
      const rawInchi = molecule.get_inchi();
      if (rawInchi && typeof rawInchi === "string" && rawInchi.startsWith("InChI=")) {
        inchi = rawInchi;
        const rawKey = toolkit.get_inchikey_for_inchi(rawInchi);
        if (rawKey && typeof rawKey === "string") {
          inchiKey = rawKey;
        }
      }
    } catch (_) {
      inchi = null;
      inchiKey = null;
    }
    return { inchi, inchiKey };
  }

  function isSaltOrSolventFragment(canonicalSmiles, heavyAtomCount) {
    if (!canonicalSmiles) return true;
    if (KNOWN_SALTS_AND_SOLVENTS.has(canonicalSmiles)) return true;
    return heavyAtomCount <= 2;
  }

  const QED_WEIGHTS = {
    MW: 0.66, ALOGP: 0.46, HBA: 0.05, HBD: 0.61,
    PSA: 0.06, ROTB: 0.65, AROM: 0.48, ALERTS: 0.95
  };
  const QED_WEIGHT_SUM = 0.66 + 0.46 + 0.05 + 0.61 + 0.06 + 0.65 + 0.48 + 0.95;

  const QED_ADS = {
    MW: [2.817065973, 392.5754953, 290.7489764, 2.419764353, 49.22325677, 65.37051707, 104.9805561],
    ALOGP: [3.172690585, 137.8624751, 2.534937431, 4.581497897, 0.822739154, 0.576295591, 131.3186604],
    HBA: [2.948620388, 160.4605972, 3.615294657, 4.435986202, 0.290141953, 1.300669958, 148.7763046],
    HBD: [1.618662227, 1010.051101, 0.985094388, 0.000000001, 0.713820843, 0.920922555, 258.1632616],
    PSA: [1.876861559, 125.2232657, 62.90773554, 87.83366614, 12.01999824, 28.51324732, 104.5686167],
    ROTB: [0.010000000, 272.4121427, 2.558379970, 1.565547684, 1.271567166, 2.758063707, 105.4420403],
    AROM: [3.217788970, 957.7374108, 2.274627939, 0.000000001, 1.317690384, 0.375760881, 312.3372610],
    ALERTS: [0.010000000, 1199.094025, -0.09002883, 0.000000001, 0.185904477, 0.875193782, 417.725314]
  };

  const QED_ACCEPTOR_SMARTS = [
    "[oH0;X2]", "[OH1;X2;v2]", "[OH0;X2;v2]", "[OH0;X1;v2]", "[O-;X1]", "[SH0;X2;v2]", "[SH0;X1;v2]",
    "[S-;X1]", "[nH0;X2]", "[NH0;X1;v3]", "[$([N;+0;X3;v3]);!$(N[C,S]=O)]"
  ];

  const QED_ALERT_SMARTS = [
    "*1[O,S,N]*1", "[S,C](=[O,S])[F,Br,Cl,I]", "[CX4][Cl,Br,I]", "[#6]S(=O)(=O)O[#6]",
    "[$([CH]),$(CC)]#CC(=O)[#6]", "[$([CH]),$(CC)]#CC(=O)O[#6]", "n[OH]",
    "[$([CH]),$(CC)]#CS(=O)(=O)[#6]", "C=C(C=O)C=O", "n1c([F,Cl,Br,I])cccc1", "[CH1](=O)", "[#8][#8]",
    "[C;!R]=[N;!R]", "[N!R]=[N!R]", "[#6](=O)[#6](=O)", "[#16][#16]", "[#7][NH2]", "C(=O)N[NH2]",
    "[#6]=S", "[$([CH2]),$([CH][CX4]),$(C([CX4])[CX4])]=[$([CH2]),$([CH][CX4]),$(C([CX4])[CX4])]",
    "C1(=[O,N])C=CC(=[O,N])C=C1", "C1(=[O,N])C(=[O,N])C=CC=C1", "a21aa3a(aa1aaaa2)aaaa3",
    "a31a(a2a(aa1)aaaa2)aaaa3", "a1aa2a3a(a1)A=AA=A3=AA=A2", "c1cc([NH2])ccc1",
    "[Hg,Fe,As,Sb,Zn,Se,se,Te,B,Si,Na,Ca,Ge,Ag,Mg,K,Ba,Sr,Be,Ti,Mo,Mn,Ru,Pd,Ni,Cu,Au,Cd,Al,Ga,Sn,Rh,Tl,Bi,Nb,Li,Pb,Hf,Ho]",
    "I", "OS(=O)(=O)[O-]", "[N+](=O)[O-]", "C(=O)N[OH]",
    "C1NC(=O)NC(=O)1", "[SH]", "[S-]", "c1ccc([Cl,Br,I,F])c([Cl,Br,I,F])c1[Cl,Br,I,F]",
    "c1cc([Cl,Br,I,F])cc([Cl,Br,I,F])c1[Cl,Br,I,F]", "[CR1]1[CR1][CR1][CR1][CR1][CR1][CR1]1",
    "[CR1]1[CR1][CR1]cc[CR1][CR1]1", "[CR2]1[CR2][CR2][CR2][CR2][CR2][CR2][CR2]1",
    "[CR2]1[CR2][CR2]cc[CR2][CR2][CR2]1", "[CH2R2]1N[CH2R2][CH2R2][CH2R2][CH2R2][CH2R2]1",
    "[CH2R2]1N[CH2R2][CH2R2][CH2R2][CH2R2][CH2R2][CH2R2]1", "C#C",
    "[OR2,NR2]@[CR2]@[CR2]@[OR2,NR2]@[CR2]@[CR2]@[OR2,NR2]", "[$([N+R]),$([n+R]),$([N+]=C)][O-]",
    "[#6]=N[OH]", "[#6]=NOC=O", "[#6](=O)[CX4,CR0X3,O][#6](=O)", "c1ccc2c(c1)ccc(=O)o2",
    "[O+,o+,S+,s+]", "N=C=O", "[NX3,NX4][F,Cl,Br,I]", "c1ccccc1OC(=O)[#6]", "[CR0]=[CR0][CR0]=[CR0]",
    "[C+,c+,C-,c-]", "N=[N+]=[N-]", "C12C(NC(N1)=O)CSC2", "c1c([OH])c([OH,NH2,NH])ccc1", "P",
    "[N,O,S]C#N", "C=C=O", "[Si][F,Cl,Br,I]", "[SX2]O", "[SiR0,CR0](c1ccccc1)(c2ccccc2)(c3ccccc3)",
    "O1CCCCC1OC2CCC3CCCCC3C2", "N=[CR0][N,n,O,S]",
    "[cR2]1[cR2][cR2]([Nv3X3,Nv4X4])[cR2][cR2][cR2]1[cR2]2[cR2][cR2][cR2]([Nv3X3,Nv4X4])[cR2][cR2]2",
    "C=[C!r]C#N", "[cR2]1[cR2]c([N+0X3R0,nX3R0])c([N+0X3R0,nX3R0])[cR2][cR2]1",
    "[cR2]1[cR2]c([N+0X3R0,nX3R0])[cR2]c([N+0X3R0,nX3R0])[cR2]1",
    "[cR2]1[cR2]c([N+0X3R0,nX3R0])[cR2][cR2]c1([N+0X3R0,nX3R0])", "[OH]c1ccc([OH,NH2,NH])cc1",
    "c1ccccc1OC(=O)O", "[SX2H0][N]", "c12ccccc1(SC(S)=N2)", "c12ccccc1(SC(=S)N2)", "c1nnnn1C=O",
    "s1c(S)nnc1NC=O", "S1C=CSC1=S", "C(=O)Onnn", "OS(=O)(=O)C(F)(F)F", "N#CC[OH]", "N#CC(=O)",
    "S(=O)(=O)C#N", "N[CH2]C#N", "C1(=O)NCC1", "S(=O)(=O)[O-,OH]", "NC[F,Cl,Br,I]", "C=[C!r]O",
    "[NX2+0]=[O+0]", "[OR0,NR0][OR0,NR0]", "C(=O)O[C,H1].C(=O)O[C,H1].C(=O)O[C,H1]", "[CX2R0][NX3R0]",
    "c1ccccc1[C;!R]=[C;!R]c2ccccc2", "[NX3R0,NX4R0,OR0,SX2R0][CX4][NX3R0,NX4R0,OR0,SX2R0]",
    "[s,S,c,C,n,N,o,O]~[n+,N+](~[s,S,c,C,n,N,o,O])(~[s,S,c,C,n,N,o,O])~[s,S,c,C,n,N,o,O]",
    "[s,S,c,C,n,N,o,O]~[nX3+,NX3+](~[s,S,c,C,n,N])~[s,S,c,C,n,N]", "[*]=[N+]=[*]", "[SX3](=O)[O-,OH]",
    "N#N", "F.F.F.F", "[R0;D2][R0;D2][R0;D2][R0;D2]", "[cR,CR]~C(=O)NC(=O)~[cR,CR]", "C=!@CC=[O,S]",
    "[#6,#8,#16][#6](=O)O[#6]", "c[C;R0](=[O,S])[#6]", "c[SX2][C;!R]", "C=C=C",
    "c1nc([F,Cl,Br,I,S])ncc1", "c1ncnc([F,Cl,Br,I,S])c1", "c1nc(c2c(n1)nc(n2)[F,Cl,Br,I])",
    "[#6]S(=O)(=O)c1ccc(cc1)F", "[15N]", "[13C]", "[18O]", "[34S]"
  ];

  const NAMED_ALERTS = [
    ["环氧化物/氮丙啶", "*1[O,S,N]*1"],
    ["酰卤/磺酰卤", "[S,C](=[O,S])[F,Br,Cl,I]"],
    ["活性卤代烷", "[CX4][Cl,Br,I]"],
    ["磺酸酯", "[#6]S(=O)(=O)O[#6]"],
    ["迈克尔受体 (炔酮/醌)", "[$([CH]),$(CC)]#CC(=O)[#6]"],
    ["醛基", "[CH1](=O)"],
    ["过氧化物", "[#8][#8]"],
    ["二硫键", "[#16][#16]"],
    ["肼基", "[#7][NH2]"],
    ["硫代羰基", "[#6]=S"],
    ["醌类", "C1(=[O,N])C=CC(=[O,N])C=C1"],
    ["邻醌", "C1(=[O,N])C(=[O,N])C=CC=C1"],
    ["芳基伯胺", "c1cc([NH2])ccc1"],
    ["硝基", "[N+](=O)[O-]"],
    ["异羟肟酸", "C(=O)N[OH]"],
    ["硫醇", "[SH]"],
    ["多卤代芳环", "c1ccc([Cl,Br,I,F])c([Cl,Br,I,F])c1[Cl,Br,I,F]"],
    ["异氰酸酯", "N=C=O"],
    ["叠氮基", "N=[N+]=[N-]"],
    ["邻苯二酚/氨基酚", "c1c([OH])c([OH,NH2,NH])ccc1"],
    ["酸酐", "[#6](=O)[CX4,CR0X3,O][#6](=O)"],
    ["长链柔性烷烃", "[R0;D2][R0;D2][R0;D2][R0;D2]"]
  ];

  let qedCache = null;

  function ensureQedCache(toolkit) {
    if (qedCache && qedCache.toolkit === toolkit) return qedCache;
    const acceptors = QED_ACCEPTOR_SMARTS.map(s => toolkit.get_qmol(s)).filter(Boolean);
    const alerts = QED_ALERT_SMARTS.map(s => toolkit.get_qmol(s)).filter(Boolean);
    const namedAlerts = NAMED_ALERTS.map(([label, smarts]) => ({ label, qmol: toolkit.get_qmol(smarts) })).filter(x => x.qmol);
    qedCache = { toolkit, acceptors, alerts, namedAlerts };
    return qedCache;
  }

  function adsValue(x, params) {
    const [a, b, c, d, e, f, dmax] = params;
    const exp1 = 1 + Math.exp(-1 * (x - c + d / 2) / e);
    const exp2 = 1 + Math.exp(-1 * (x - c - d / 2) / f);
    const val = a + (b / exp1) * (1 - 1 / exp2);
    return Math.min(1, Math.max(0, val / dmax));
  }

  function computeQEDAndAlerts(toolkit, molecule, descriptors) {
    const cache = ensureQedCache(toolkit);
    let hbaCount = 0;
    for (const acc of cache.acceptors) {
      const raw = molecule.get_substruct_matches(acc);
      if (raw && raw !== "[]") {
        const parsed = JSON.parse(raw);
        if (Array.isArray(parsed)) hbaCount += parsed.length;
      }
    }
    let alertCount = 0;
    for (const alt of cache.alerts) {
      const raw = molecule.get_substruct_match(alt);
      if (raw && raw !== "{}") alertCount += 1;
    }
    const structuralAlerts = [];
    for (const item of cache.namedAlerts) {
      const raw = molecule.get_substruct_match(item.qmol);
      if (raw && raw !== "{}") structuralAlerts.push(item.label);
    }

    const props = {
      MW: descriptors.amw || 0,
      ALOGP: descriptors.CrippenClogP || 0,
      HBA: hbaCount,
      HBD: descriptors.NumHBD || 0,
      PSA: descriptors.tpsa || 0,
      ROTB: descriptors.NumRotatableBonds || 0,
      AROM: descriptors.NumAromaticRings || 0,
      ALERTS: alertCount
    };

    let weightedLogSum = 0;
    for (const key of Object.keys(QED_WEIGHTS)) {
      let d = adsValue(props[key], QED_ADS[key]);
      if (d <= 0) d = 1e-12;
      weightedLogSum += QED_WEIGHTS[key] * Math.log(d);
    }
    const qed = Math.exp(weightedLogSum / QED_WEIGHT_SUM);
    return { qed, structuralAlerts };
  }

  function collectFragments(toolkit, molecule, includeSvg) {
    const frags = molecule.get_frags();
    const fragments = [];
    try {
      const count = frags && frags.molList ? frags.molList.size() : 0;
      for (let i = 0; i < count; i += 1) {
        const frag = frags.molList.at(i);
        try {
          const canonicalSmiles = frag.get_smiles();
          const descriptors = JSON.parse(frag.get_descriptors());
          const graph = JSON.parse(frag.get_json());
          const formula = molecularFormula(graph);
          const heavyAtomCount = descriptors.NumHeavyAtoms || 0;
          const { inchiKey } = safeInchiAndKey(toolkit, frag);
          const entry = {
            index: i,
            canonicalSmiles,
            formula,
            molecularWeight: descriptors.amw,
            heavyAtomCount,
            inchiKey,
            isSaltOrSolvent: isSaltOrSolventFragment(canonicalSmiles, heavyAtomCount)
          };
          if (includeSvg) {
            entry.svg = frag.get_svg(220, 160);
          }
          fragments.push(entry);
        } finally {
          frag.delete();
        }
      }
    } finally {
      if (frags && frags.molList && typeof frags.molList.delete === "function") {
        frags.molList.delete();
      }
      if (frags && frags.mappings && typeof frags.mappings.delete === "function") {
        frags.mappings.delete();
      }
    }

    const fragmentCount = fragments.length;
    const organicCores = fragments.filter(frag => !frag.isSaltOrSolvent && frag.heavyAtomCount >= 6);
    const isMultiCoreMixture = organicCores.length >= 2;
    let parentCanonicalSmiles = null;
    let parentInchiKey = null;
    if (fragmentCount > 1) {
      const candidates = fragments.filter(frag => !frag.isSaltOrSolvent);
      const pool = candidates.length > 0 ? candidates : fragments;
      const sorted = [...pool].sort((left, right) => {
        return (right.heavyAtomCount - left.heavyAtomCount) || ((right.molecularWeight || 0) - (left.molecularWeight || 0));
      });
      if (sorted[0] && sorted[0].heavyAtomCount > 2) {
        parentCanonicalSmiles = sorted[0].canonicalSmiles || null;
        parentInchiKey = sorted[0].inchiKey || null;
      }
    }

    return {
      fragmentCount,
      isMultiCoreMixture,
      parentCanonicalSmiles,
      parentInchiKey,
      fragments
    };
  }

  function analyze() {
    const { toolkit, args } = resolveToolkitAndArgs(arguments);
    const input = args[0];
    if (typeof input !== "string" || !input.trim()) {
      return {
        computable: false,
        reason: "未提供分子结构输入。",
        version: toolkit.version(),
        hasPlaceholderAtom: false
      };
    }
    const molecule = toolkit.get_mol(input);
    if (!molecule) {
      return {
        computable: false,
        reason: "结构含未展开基团或无法解析。",
        version: toolkit.version(),
        hasPlaceholderAtom: hasPlaceholderText(input)
      };
    }
    try {
      const graph = JSON.parse(molecule.get_json());
      const defaults = (graph.defaults && graph.defaults.atom) || {};
      const hasDummyAtom = (graph.molecules && graph.molecules[0] && graph.molecules[0].atoms || []).some(raw => {
        const z = raw.z !== undefined ? raw.z : defaults.z;
        return z === 0;
      });
      const formula = molecularFormula(graph);
      if (!formula || hasDummyAtom) {
        return {
          computable: false,
          reason: "结构含未定义的变量原子。",
          version: toolkit.version(),
          hasPlaceholderAtom: true
        };
      }
      const descriptors = JSON.parse(molecule.get_descriptors());
      const { inchi, inchiKey } = safeInchiAndKey(toolkit, molecule);
      const fragSummary = collectFragments(toolkit, molecule, false);
      const { qed, structuralAlerts } = computeQEDAndAlerts(toolkit, molecule, descriptors);
      return {
        computable: true,
        version: toolkit.version(),
        canonicalSmiles: molecule.get_smiles(),
        formula,
        molecularWeight: descriptors.amw,
        exactMass: descriptors.exactmw,
        unspecifiedStereoCenters: descriptors.NumUnspecifiedAtomStereoCenters || 0,
        hbd: descriptors.NumHBD,
        hba: descriptors.NumHBA,
        tpsa: descriptors.tpsa,
        rotatableBonds: descriptors.NumRotatableBonds,
        ringCount: descriptors.NumRings,
        clogP: descriptors.CrippenClogP,
        heavyAtomCount: descriptors.NumHeavyAtoms,
        fsp3: descriptors.FractionCSP3,
        aromaticRings: descriptors.NumAromaticRings,
        heteroatoms: descriptors.NumHeteroatoms,
        amideBonds: descriptors.NumAmideBonds,
        lipinskiHBA: descriptors.lipinskiHBA,
        lipinskiHBD: descriptors.lipinskiHBD,
        inchi,
        inchiKey,
        qed,
        structuralAlerts,
        fragmentCount: fragSummary.fragmentCount,
        isMultiCoreMixture: fragSummary.isMultiCoreMixture,
        parentCanonicalSmiles: fragSummary.parentCanonicalSmiles,
        parentInchiKey: fragSummary.parentInchiKey,
        hasPlaceholderAtom: false,
        fingerprint: molecule.get_morgan_fp(JSON.stringify({ radius: 2, nBits: 2048 })),
        molBlock: molecule.get_molblock(),
        svg: molecule.get_svg(420, 280)
      };
    } finally {
      molecule.delete();
    }
  }

  function analyzeCandidate() {
    const { toolkit, args } = resolveToolkitAndArgs(arguments);
    const smiles = typeof args[0] === "string" ? args[0].trim() : "";
    const molBlock = typeof args[1] === "string" && args[1].trim().length > 0 ? args[1] : "";
    const smilesUnexpanded = typeof args[2] === "string" ? args[2] : "";

    if (!smiles && !molBlock) {
      return {
        computable: false,
        reason: "未提供分子结构输入。",
        version: toolkit.version(),
        hasPlaceholderAtom: hasPlaceholderText(smilesUnexpanded),
        structureSource: null,
        structureConflict: null
      };
    }

    if (!smiles) {
      const res = analyze(toolkit, molBlock);
      res.structureSource = "mol_block";
      res.structureConflict = null;
      return res;
    }

    if (!molBlock) {
      const res = analyze(toolkit, smiles);
      res.structureSource = "smiles_expanded";
      res.structureConflict = null;
      return res;
    }

    const resSmiles = analyze(toolkit, smiles);
    const resMol = analyze(toolkit, molBlock);
    const hasColonAromatic = /:[A-Za-z*\[]/.test(smilesUnexpanded);

    if (!resSmiles.computable && resMol.computable) {
      resMol.structureSource = "mol_block";
      resMol.structureConflict = null;
      return resMol;
    }
    if (resSmiles.computable && !resMol.computable) {
      resSmiles.structureSource = "smiles_expanded";
      resSmiles.structureConflict = null;
      return resSmiles;
    }
    if (!resSmiles.computable && !resMol.computable) {
      const chosen = resMol.hasPlaceholderAtom ? resMol : resSmiles;
      chosen.structureSource = resMol.hasPlaceholderAtom ? "mol_block" : "smiles_expanded";
      chosen.structureConflict = null;
      return chosen;
    }

    if (resSmiles.canonicalSmiles === resMol.canonicalSmiles) {
      resSmiles.structureSource = "smiles_expanded";
      resSmiles.structureConflict = null;
      return resSmiles;
    }

    const sameHeavyAtoms = resMol.heavyAtomCount === resSmiles.heavyAtomCount;
    const moreAromatic = (resMol.aromaticRings || 0) > (resSmiles.aromaticRings || 0);
    const fewerFalseStereo = (resMol.aromaticRings || 0) === (resSmiles.aromaticRings || 0) &&
      (resMol.unspecifiedStereoCenters || 0) < (resSmiles.unspecifiedStereoCenters || 0);

    if (sameHeavyAtoms && (hasColonAromatic || moreAromatic || fewerFalseStereo)) {
      resMol.structureSource = "mol_block";
      resMol.structureConflict = null;
      return resMol;
    }

    resSmiles.structureSource = "smiles_expanded";
    resSmiles.structureConflict = "mol_block_mismatch";
    return resSmiles;
  }

  function substructure() {
    const { toolkit, args } = resolveToolkitAndArgs(arguments);
    const input = args[0];
    const query = args[1];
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

  function renderReactionSvg() {
    const { toolkit, args } = resolveToolkitAndArgs(arguments);
    const reactionSmiles = typeof args[0] === "string" ? args[0].trim() : "";
    const width = typeof args[1] === "number" ? args[1] : 480;
    const height = typeof args[2] === "number" ? args[2] : 180;
    if (!reactionSmiles || typeof toolkit.get_rxn !== "function") return null;
    const rxn = toolkit.get_rxn(reactionSmiles);
    if (!rxn) return null;
    try {
      return rxn.get_svg(width, height);
    } finally {
      rxn.delete();
    }
  }

  function splitFragments() {
    const { toolkit, args } = resolveToolkitAndArgs(arguments);
    const input = typeof args[0] === "string" ? args[0] : "";
    if (!input.trim()) {
      return { computable: false, reason: "未提供分子结构输入。", fragmentCount: 0, isMultiCoreMixture: false, fragments: [] };
    }
    const molecule = toolkit.get_mol(input);
    if (!molecule) {
      return { computable: false, reason: "结构无法解析。", fragmentCount: 0, isMultiCoreMixture: false, fragments: [] };
    }
    try {
      const summary = collectFragments(toolkit, molecule, true);
      return {
        computable: true,
        fragmentCount: summary.fragmentCount,
        isMultiCoreMixture: summary.isMultiCoreMixture,
        parentCanonicalSmiles: summary.parentCanonicalSmiles,
        parentInchiKey: summary.parentInchiKey,
        fragments: summary.fragments
      };
    } finally {
      molecule.delete();
    }
  }

  function computeMCSDiff() {
    const { toolkit, args } = resolveToolkitAndArgs(arguments);
    const smilesA = typeof args[0] === "string" ? args[0].trim() : "";
    const smilesB = typeof args[1] === "string" ? args[1].trim() : "";
    if (!smilesA || !smilesB || typeof toolkit.get_mcs_as_smarts !== "function") {
      return { computable: false, reason: "缺少有效的对比结构。" };
    }
    const molA = toolkit.get_mol(smilesA);
    const molB = toolkit.get_mol(smilesB);
    if (!molA || !molB) {
      molA?.delete();
      molB?.delete();
      return { computable: false, reason: "结构无法解析。" };
    }
    const list = new toolkit.MolList();
    let pattern = null;
    try {
      list.append(molA);
      list.append(molB);
      const mcsSmarts = toolkit.get_mcs_as_smarts(list, JSON.stringify({}));
      if (!mcsSmarts) {
        return { computable: false, reason: "未找到最大公共子结构。" };
      }
      pattern = toolkit.get_qmol(mcsSmarts);
      if (!pattern) {
        return { computable: false, reason: "无法解析公共子结构模式。" };
      }
      const matchA = JSON.parse(molA.get_substruct_match(pattern)).atoms || [];
      const matchB = JSON.parse(molB.get_substruct_match(pattern)).atoms || [];
      const descA = JSON.parse(molA.get_descriptors());
      const descB = JSON.parse(molB.get_descriptors());
      const matchSetA = new Set(matchA);
      const matchSetB = new Set(matchB);
      const diffAtomsA = [];
      for (let i = 0; i < (descA.NumHeavyAtoms || 0); i += 1) {
        if (!matchSetA.has(i)) diffAtomsA.push(i);
      }
      const diffAtomsB = [];
      for (let i = 0; i < (descB.NumHeavyAtoms || 0); i += 1) {
        if (!matchSetB.has(i)) diffAtomsB.push(i);
      }
      const svgA = molA.get_svg_with_highlights(JSON.stringify({ atoms: diffAtomsA, width: 260, height: 180 }));
      const svgB = molB.get_svg_with_highlights(JSON.stringify({ atoms: diffAtomsB, width: 260, height: 180 }));
      return {
        computable: true,
        mcsSmarts,
        matchedAtomsA: matchA,
        matchedAtomsB: matchB,
        svgA,
        svgB,
        deltaMW: (descB.amw || 0) - (descA.amw || 0),
        deltaClogP: (descB.CrippenClogP || 0) - (descA.CrippenClogP || 0),
        deltaTPSA: (descB.tpsa || 0) - (descA.tpsa || 0),
        deltaFsp3: (descB.FractionCSP3 || 0) - (descA.FractionCSP3 || 0)
      };
    } finally {
      pattern?.delete();
      list.delete();
      molA.delete();
      molB.delete();
    }
  }

  globalThis.papericoChemistry = {
    analyze,
    analyzeSmiles: analyze,
    analyzeCandidate,
    substructure,
    renderReactionSvg,
    splitFragments,
    computeMCSDiff
  };
})();
