// Splits a Copilot answer's Markdown into blocks for the dock's renderer (markdown.tsx). Pure, so it's tested on its own.

/**
 * A link label that reads like one of the app's own buttons, or an approval: the dock shows the link's address instead,
 * so an answer can't pose as the proposal card's buttons (ADR 0032). It's tested on the label with look-alike letters
 * folded (buttonLike).
 */
export const BUTTON_LIKE_LABEL = /\b(review and confirm|confirm(ed|s)?|approve[ds]?|approval|send|stop now|run all|sign in|allow|grant)\b/i;

// Cyrillic and Greek letters that look like Latin ones, by code point, so "Rev\u0456ew and c\u043enfirm" reads as the words it
// shows (the review of the built code, 2026-12-09).
const LOOK_ALIKES: Record<string, string> = {
    // Cyrillic small: a, be (b), ie (e), ka, em, en (h), o, er (p), es (c), te, u (y), ha (x), dze (s), i, je, komi de (d), qa, we, palochka (l).
    "\u0430": "a", "\u0432": "b", "\u0435": "e", "\u043a": "k", "\u043c": "m", "\u043d": "h", "\u043e": "o", "\u0440": "p", "\u0441": "c", "\u0442": "t",
    "\u0443": "y", "\u0445": "x", "\u0455": "s", "\u0456": "i", "\u0458": "j", "\u0501": "d", "\u051b": "q", "\u051d": "w", "\u04cf": "l",
    // Cyrillic capital: A, Ve (B), Ie (E), Ka, Em, En (H), O, Er (P), Es (C), Te, U (Y), Ha (X), Dze (S), I, Je.
    "\u0410": "A", "\u0412": "B", "\u0415": "E", "\u041a": "K", "\u041c": "M", "\u041d": "H", "\u041e": "O", "\u0420": "P", "\u0421": "C", "\u0422": "T",
    "\u0423": "Y", "\u0425": "X", "\u0405": "S", "\u0406": "I", "\u0408": "J",
    // Greek small: alpha, iota, kappa, nu (v), omicron, rho (p), tau, upsilon (u), chi (x).
    "\u03b1": "a", "\u03b9": "i", "\u03ba": "k", "\u03bd": "v", "\u03bf": "o", "\u03c1": "p", "\u03c4": "t", "\u03c5": "u", "\u03c7": "x",
    // Greek capital: Alpha, Beta, Epsilon, Zeta, Eta (H), Iota, Kappa, Mu, Nu, Omicron, Rho (P), Tau, Upsilon (Y), Chi (X).
    "\u0391": "A", "\u0392": "B", "\u0395": "E", "\u0396": "Z", "\u0397": "H", "\u0399": "I", "\u039a": "K", "\u039c": "M", "\u039d": "N", "\u039f": "O",
    "\u03a1": "P", "\u03a4": "T", "\u03a5": "Y", "\u03a7": "X",
};

/** Whether a label reads like a button once its compatibility forms, marks, invisible characters, and look-alikes are folded. */
export function buttonLike(label: string): boolean {
    const folded = label
        .normalize("NFKD")
        .replace(/[\p{M}\p{Cf}]/gu, "")
        .replace(/[\u0370-\u03ff\u0400-\u052f]/g, (c) => LOOK_ALIKES[c] ?? c);
    return BUTTON_LIKE_LABEL.test(folded);
}

/** A label's own host: the label read as an address, or as a bare host name; "" when it's neither. */
function labelHost(label: string): string {
    const text = label.trim();
    if (!text || /\s/.test(text)) return "";
    for (const candidate of [text, `https://${text}`]) {
        try {
            const url = new URL(candidate);
            if ((url.protocol === "https:" || url.protocol === "http:") && url.host) return url.host.toLowerCase();
        } catch {
            // Not an address.
        }
    }
    return "";
}

/**
 * What a link in an answer shows: its label, or its address when the label reads like a button; and its host, after it,
 * unless the label is that host's own address or name. A label that merely contains the host ("t.co" in "microsoft.com")
 * still shows it (the review of the built code, 2026-12-09).
 */
export function linkView(label: string, href: string): { text: string; host: string } {
    let host = "";
    try {
        host = new URL(href).host.toLowerCase();
    } catch {
        host = "";
    }
    const text = buttonLike(label) ? href : label;
    return { text, host: host && labelHost(text) !== host ? host : "" };
}

export type Block =
    | { kind: "heading"; level: number; text: string }
    | { kind: "paragraph"; text: string }
    | { kind: "list"; ordered: boolean; items: string[] }
    | { kind: "code"; lang: string; text: string }
    | { kind: "table"; head: string[]; rows: string[][] }
    | { kind: "quote"; text: string }
    | { kind: "rule" };

const splitRow = (line: string) =>
    line
        .trim()
        .replace(/^\|/, "")
        .replace(/\|$/, "")
        .split("|")
        .map((c) => c.trim());

/**
 * While an answer streams, closes a code fence, bold, or inline code whose closing marker hasn't arrived yet, so the
 * partial text renders formatted instead of showing raw markers. Display only: the stored text is never changed.
 */
export function closeOpenMarks(markdown: string): string {
    const fences = (markdown.match(/^```/gm) ?? []).length;
    if (fences % 2 === 1) return `${markdown}\n\`\`\``;
    const prose = markdown.replace(/^```[\s\S]*?^```/gm, "");
    let closed = markdown;
    if ((prose.replace(/``+/g, "").match(/`/g) ?? []).length % 2 === 1) closed += "`";
    if ((prose.replace(/`[^`\n]*`/g, "").match(/\*\*/g) ?? []).length % 2 === 1) closed += "**";
    return closed;
}

export function parseBlocks(markdown: string): Block[] {
    const lines = markdown.replace(/\r\n/g, "\n").split("\n");
    const blocks: Block[] = [];
    let i = 0;
    while (i < lines.length) {
        const line = lines[i];
        const trimmed = line.trim();
        if (!trimmed) {
            i++;
            continue;
        }
        const fence = /^```\s*([\w+-]*)/.exec(trimmed);
        if (fence) {
            const body: string[] = [];
            i++;
            while (i < lines.length && !/^```/.test(lines[i].trim())) body.push(lines[i++]);
            i++;
            blocks.push({ kind: "code", lang: fence[1] ?? "", text: body.join("\n") });
            continue;
        }
        const heading = /^(#{1,4})\s+(.*)$/.exec(trimmed);
        if (heading) {
            blocks.push({ kind: "heading", level: heading[1].length, text: heading[2] });
            i++;
            continue;
        }
        if (/^(-{3,}|\*{3,}|_{3,})$/.test(trimmed)) {
            blocks.push({ kind: "rule" });
            i++;
            continue;
        }
        if (trimmed.startsWith("|") && i + 1 < lines.length && /^\|?\s*:?-{2,}/.test(lines[i + 1].trim())) {
            const head = splitRow(trimmed);
            const rows: string[][] = [];
            i += 2;
            while (i < lines.length && lines[i].trim().startsWith("|")) rows.push(splitRow(lines[i++]));
            blocks.push({ kind: "table", head, rows });
            continue;
        }
        if (/^>\s?/.test(trimmed)) {
            const body: string[] = [];
            while (i < lines.length && /^>\s?/.test(lines[i].trim())) body.push(lines[i++].trim().replace(/^>\s?/, ""));
            blocks.push({ kind: "quote", text: body.join(" ") });
            continue;
        }
        const bullet = /^([-*+]|\d+[.)])\s+/;
        if (bullet.test(trimmed)) {
            const ordered = /^\d/.test(trimmed);
            const items: string[] = [];
            while (i < lines.length && lines[i].trim()) {
                const t = lines[i].trim();
                if (bullet.test(t)) items.push(t.replace(bullet, ""));
                else if (items.length > 0) items[items.length - 1] += ` ${t}`;
                i++;
            }
            blocks.push({ kind: "list", ordered, items });
            continue;
        }
        const body: string[] = [];
        while (i < lines.length && lines[i].trim() && !/^(#{1,4}\s|```|>|\||[-*+]\s|\d+[.)]\s)/.test(lines[i].trim())) body.push(lines[i++].trim());
        if (body.length === 0) body.push(lines[i++].trim());
        blocks.push({ kind: "paragraph", text: body.join(" ") });
    }
    return blocks;
}

