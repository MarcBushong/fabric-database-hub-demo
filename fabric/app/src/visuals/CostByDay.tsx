// The FinOps lens's cost by day (W2-e): one column per UTC day of the period, stacked by what each resource serves. A day
// no read covered is a hatched gap labeled "not read", never a zero; the last 3 days of a resource group's newest read are
// lighter, "still changing"; and one currency per chart, so costs in different currencies are never added together.

import { COST_GROUP_COLOR, COST_GROUP_LABEL, COST_GROUPS, dayRuns, formatMoney, type CostDay, type CostGroup } from "@/lib/finops";
import { formatDayUtc } from "@/lib/format";

const dayDate = (day: string) => new Date(`${day}T00:00:00Z`);

export function CostByDay({ days, currency, heading, notes = true }: { days: readonly CostDay[]; currency: string; heading?: string; notes?: boolean }) {
    const amountOf = (d: CostDay, g?: CostGroup) => (g ? (d.byGroup[g] ?? []) : d.total).find((m) => m.currency === currency)?.amount ?? 0;
    const max = Math.max(0, ...days.map((d) => amountOf(d)));
    const groups = COST_GROUPS.filter((g) => days.some((d) => amountOf(d, g) > 0));
    const every = Math.max(1, Math.ceil(days.length / 10));
    const notRead = days.filter((d) => d.status === "notread").map((d) => d.day);
    const changing = days.filter((d) => d.stillChanging && d.status !== "notread").map((d) => d.day);
    const partly = days.filter((d) => d.status === "partly");
    const dayLabel = (d: CostDay) =>
        d.status === "notread"
            ? `${formatDayUtc(dayDate(d.day))}: not read`
            : `${formatDayUtc(dayDate(d.day))}: ${formatMoney({ currency, amount: amountOf(d) })}${d.status === "partly" ? `, partly read (${d.missing.join(", ")} not read)` : ""}${d.stillChanging ? ", still changing" : ""}`;
    return (
        <div className="cd">
            {heading ? <h4 className="cd-heading">{heading}</h4> : null}
            <p className="cd-max">{max > 0 ? `Highest day: ${formatMoney({ currency, amount: max })}` : "No cost on the days read"}</p>
            <div className="cd-plot" role="img" aria-label={`Actual cost per day in ${currency}: ${days.map(dayLabel).join("; ")}.`}>
                {days.map((d) => (
                    <div key={d.day} className={`cd-day cd-${d.status}${d.stillChanging ? " cd-changing" : ""}`} title={dayLabel(d)}>
                        {d.status === "notread" ? (
                            <span className="cd-gap" />
                        ) : (
                            groups.map((g) => {
                                const value = amountOf(d, g);
                                return value > 0 ? <span key={g} className="cd-seg" style={{ height: `${(value / max) * 100}%`, background: COST_GROUP_COLOR[g] }} /> : null;
                            })
                        )}
                        {d.stillChanging && d.status !== "notread" ? (
                            <span className="cd-flag" aria-hidden="true">
                                ~
                            </span>
                        ) : null}
                    </div>
                ))}
            </div>
            <div className="cd-axis" aria-hidden="true">
                {days.map((d, i) => (
                    <span key={d.day}>{i % every === 0 ? formatDayUtc(dayDate(d.day)) : ""}</span>
                ))}
            </div>
            <ul className="cd-legend" aria-label="Legend">
                {groups.map((g) => (
                    <li key={g}>
                        <i style={{ background: COST_GROUP_COLOR[g] }} aria-hidden="true" />
                        {COST_GROUP_LABEL[g]}
                    </li>
                ))}
                <li>
                    <i className="cd-gap" aria-hidden="true" />
                    Not read: no cost known, never a zero
                </li>
                <li>
                    <i className="cd-swatch-changing" aria-hidden="true" />~ Still changing
                </li>
            </ul>
            {notes && notRead.length > 0 ? <p className="cd-note">{`Not read: ${dayRuns(notRead)}. No read of Cost Management covered these days yet.`}</p> : null}
            {notes && changing.length > 0 ? <p className="cd-note">{`Still changing: ${dayRuns(changing)}, the last 3 days of the newest read, which Cost Management can still update.`}</p> : null}
            {notes && partly.length > 0 ? <p className="cd-note">{`Partly read: ${dayRuns(partly.map((d) => d.day))}, where ${[...new Set(partly.flatMap((d) => d.missing))].join(", ")} wasn't read: a session's stop reads the demo's resource group only.`}</p> : null}
        </div>
    );
}
