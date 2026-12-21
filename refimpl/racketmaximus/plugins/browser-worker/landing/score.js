// The scoring rules of bench-set.json, written once for the page. The server-side
// run (test/calibrate-accuracy.py) implements the same four rules; the set's own
// `rules` block is the statement both are held to, and a change to one is a change
// to the set's version.

export function normalize(s) {
  return String(s ?? "").normalize("NFKC").toLowerCase()
    .replace(/[^\p{L}\p{N}\s]/gu, "").replace(/\s+/g, " ").trim();
}

const JA = /[぀-ヿ㐀-鿿]/u;
const JA_ALL = /[぀-ヿ㐀-鿿]/gu;

function edits(a, b) {
  const prev = Array.from({ length: b.length + 1 }, (_, j) => j);
  for (let i = 1; i <= a.length; i++) {
    let diag = prev[0]; prev[0] = i;
    for (let j = 1; j <= b.length; j++) {
      const up = prev[j];
      prev[j] = Math.min(prev[j] + 1, prev[j - 1] + 1, diag + (a[i - 1] === b[j - 1] ? 0 : 1));
      diag = up;
    }
  }
  return prev[b.length];
}

// word error rate, or the character error rate for a reference with no spaces:
// { rate, unit } where unit is "word" or "char"
export function errorRate(hyp, ref) {
  const r = normalize(ref), h = normalize(hyp);
  const byChar = !r.includes(" ") && JA.test(r);
  const R = byChar ? [...r.replace(/ /g, "")] : r.split(" ").filter(Boolean);
  const H = byChar ? [...h.replace(/ /g, "")] : h.split(" ").filter(Boolean);
  const unit = byChar ? "char" : "word";
  if (R.length === 0) return { rate: H.length ? 1 : 0, unit };
  return { rate: edits(H, R) / R.length, unit };
}

export function inLanguage(text, lang) {
  const t = String(text ?? "");
  const ja = (t.match(JA_ALL) || []).length;
  if (lang === "ja") return ja > 0;
  const letters = (t.match(/\p{L}/gu) || []).length;
  return letters === 0 ? true : ja / letters < 0.3;
}

export function answerCorrect(answer, item) {
  const a = normalize(answer);
  const facts = item.must.every((group) => group.some((alt) => a.includes(normalize(alt))));
  return { correct: facts && inLanguage(answer, item.lang), facts, language: inLanguage(answer, item.lang) };
}
