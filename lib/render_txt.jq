# Plain text report (and the email summary when $mode == "summary").
include "common";

def padr($w): tostring | if length < $w then . + (" " * ($w - length)) else . end;
def fmt_table($cols; $rows):
  [range(0; $cols|length) as $i | ([$cols[$i]] + [$rows[] | .[$i]] | map(tostring | length) | max)] as $w
  | def line: [range(0; $w|length) as $i | (.[$i] | padr($w[$i]))] | join("  ") | sub(" +$"; "");
    ([$cols | line] + [[$w[] | "-" * .] | join("  ")] + [$rows[] | line]);
def stat: if . == "" then "-" else . end;
def ttable($t):
  ($t.cols + (if $t.show_status then ["Status"] else [] end) + (if $t.show_note then ["Note"] else [] end)) as $hdr
  | [$t.rows[] | .cells + (if $t.show_status then [.status | stat] else [] end) + (if $t.show_note then [.note] else [] end)] as $rows
  | fmt_table($hdr; $rows) | map("  " + .);
def blocks:
  reduce (to_entries[]) as $e ([];
    if $e.value.skipped != null and (length > 0) and (.[-1].skipped == $e.value.skipped)
    then .[-1].last = ($e.key + 1) | .[-1].titles += [$e.value.title]
    else . + [$e.value + {first: ($e.key + 1), last: ($e.key + 1), titles: [$e.value.title]}] end);
def eq: "=" * 78;

. as $m
| (["MongoDB Health Check Report", eq,
    "Run time        : \($meta.run_time)",
    "Servers checked : \($m.counts.total) (\($m.counts.ok) OK, \($m.counts.warn) WARN, \($m.counts.crit) CRITICAL)",
    "Overall status  : \($m.worst)", "", "SUMMARY", ("-" * 78)]
   + fmt_table(["Server","Port open","Connected","Version","Role","Uptime","Worst status"];
               [$m.servers[] | [.name, .summary.port, .summary.connected, .summary.version, .summary.role, .summary.uptime, .worst]])) as $head
| (if $mode == "summary" then
    $head + ["", "PROBLEMS (WARN and CRITICAL checks)", ("-" * 78)]
    + ([$m.servers[] as $s | $s.sections[] as $sec | $sec.tables[] | .rows[] | select(.status == "WARN" or .status == "CRITICAL")
        | "  \(.status | padr(8))  \($s.name)  \($sec.title): \(.cells | map(tostring) | join(" | "))" + (if .note != "" then "  (\(.note))" else "" end)]
       | if length == 0 then ["  None. All checks are OK."] else . end)
    + ["", "Report files:"] + ($meta.outputs | map("  " + .))
  else
    $head
    + ([$m.servers[] | ["", eq, "SERVER: \(.name)    Worst status: \(.worst)", eq]
        + ([.sections | blocks[] |
            if .skipped != null then
              if .first == .last then ["", "\(.first). \(.title)", ("-" * ("\(.first). \(.title)" | length)), "  Not checked: \(.skipped)."]
              else ("\(.first). \(.titles[0]) - \(.last). \(.titles[-1])") as $h
                | ["", $h, ("-" * ($h|length)), "  Not checked: \(.skipped).", "  Checks skipped: \(.titles | join(", "))."] end
            else ("\(.first). \(.title)") as $h
              | ["", $h, ("-" * ($h|length))] + ([.tables[] | ttable(.) + [""]] | add | .[:-1]) + (.notes | map("  Note: " + .)) end] | add)] | add)
    + ["", eq, "THRESHOLDS USED (from \($meta.conf))", eq]
    + fmt_table(["Setting","Value","Meaning"]; $meta.thresholds)
    + ["", "Output files:"] + ($meta.outputs | map("  " + .))
  end) | join("\n") + "\n"
