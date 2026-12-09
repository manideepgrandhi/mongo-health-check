# HTML report: self-contained, light/dark follows the device, tables turn into cards on a phone.
# Input: the model from evaluate.jq. $meta: run_time, conf, outputs, thresholds.
include "common";

def cls: {"OK":"ok","WARN":"warn","CRITICAL":"crit","N/A":"na","Yes":"ok","No":"crit"}[.] // "";
def badge: if . == "" or . == null then "" else "<span class=\"b \(cls)\">\(@html)</span>" end;
def css: "
:root{--bg:#f6f7f9;--card:#fff;--fg:#1f2328;--muted:#5b636c;--line:#d8dde3;--th:#eef1f4;
--ok-bg:#e3f5e8;--ok:#1a7f37;--warn-bg:#fff4d6;--warn:#9a6700;--crit-bg:#fde2e1;--crit:#c62828;--na-bg:#eceef1;--na:#5b636c;--accent:#0b5cad}
@media (prefers-color-scheme:dark){:root{--bg:#0f141a;--card:#171d25;--fg:#e6e9ee;--muted:#9aa4b1;--line:#2c3542;--th:#1f2731;
--ok-bg:#12351f;--ok:#5fd38a;--warn-bg:#3a2e0d;--warn:#f0c14b;--crit-bg:#431a1a;--crit:#ff7b72;--na-bg:#252c36;--na:#9aa4b1;--accent:#6cb2ff}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--fg);font:14px/1.45 -apple-system,Segoe UI,Roboto,Arial,sans-serif}
main{max-width:1200px;margin:0 auto;padding:16px}h1{font-size:22px;margin:0 0 4px}h2{font-size:18px;margin:0}h3{font-size:15px;margin:18px 0 6px;color:var(--accent)}
a{color:var(--accent)}.sub{color:var(--muted);margin:0 0 14px}.card{background:var(--card);border:1px solid var(--line);border-radius:8px;padding:14px;margin:14px 0}
.card.warn{border-left:5px solid var(--warn)}.card.crit{border-left:5px solid var(--crit)}.card.ok{border-left:5px solid var(--ok)}
.sh{display:flex;gap:10px;align-items:center;flex-wrap:wrap}.tw{overflow-x:auto;margin-top:6px}
table{border-collapse:collapse;width:100%;font-size:13px}th,td{border:1px solid var(--line);padding:5px 8px;text-align:left;vertical-align:top}
th{background:var(--th)}td.first{font-weight:600}
.b{display:inline-block;padding:1px 8px;border-radius:10px;font-size:12px;font-weight:600;white-space:nowrap}
.b.ok{background:var(--ok-bg);color:var(--ok)}.b.warn{background:var(--warn-bg);color:var(--warn)}.b.crit{background:var(--crit-bg);color:var(--crit)}.b.na{background:var(--na-bg);color:var(--na)}
.n,.note{color:var(--muted)}.note{margin:6px 0 0;font-size:13px}code{font-family:Consolas,Menlo,monospace;font-size:12.5px;word-break:break-all}
ul.paths{padding-left:18px;margin:6px 0}footer{color:var(--muted);font-size:12px;margin:18px 0}
@media (max-width:600px){
main{padding:8px}h1{font-size:19px}
table.stack thead{display:none}
table.stack,table.stack tbody{display:block;width:100%}table.stack tr{display:flex;flex-direction:column}
table.stack tr{border:1px solid var(--line);border-radius:6px;margin:0 0 8px;padding:4px 0}
table.stack td{border:0;display:grid;grid-template-columns:38% 1fr;gap:6px;padding:2px 8px;overflow-wrap:break-word}
table.stack td:before{content:attr(data-l);color:var(--muted);font-weight:600}
table.stack td.empty{display:none}
table.stack td.first{display:block;border-bottom:1px dashed var(--line);padding-bottom:3px;margin-bottom:2px}
}
";

def table($t):
  ($t.cols + (if $t.show_status then ["Status"] else [] end) + (if $t.show_note then ["Note"] else [] end)) as $hdr
  | "<div class=\"tw\"><table class=\"stack\"><thead><tr>" + ($hdr | map("<th>\(@html)</th>") | join("")) + "</tr></thead><tbody>\n"
  + ([$t.rows[] as $r
      | "<tr>"
        + ([range(0; $t.cols|length) as $i
            | if $i == 0 then "<td class=\"first\">\($r.cells[0] | tostring | @html)</td>"
              else "<td data-l=\"\($t.cols[$i] | @html)\">\($r.cells[$i] | tostring | @html)</td>" end] | join(""))
        + (if $t.show_status then "<td data-l=\"Status\"\(if $r.status == "" then " class=\"empty\"" else "" end)>\($r.status | badge)</td>" else "" end)
        + (if $t.show_note then "<td class=\"n\(if $r.note == "" then " empty" else "" end)\" data-l=\"Note\">\($r.note | @html)</td>" else "" end)
        + "</tr>"] | join("\n"))
  + "</tbody></table></div>";

# Group consecutive skipped sections with the same reason into one block.
def blocks:
  reduce (to_entries[]) as $e ([];
    if $e.value.skipped != null and (length > 0) and (.[-1].skipped == $e.value.skipped)
    then .[-1].last = ($e.key + 1) | .[-1].titles += [$e.value.title]
    else . + [$e.value + {first: ($e.key + 1), last: ($e.key + 1), titles: [$e.value.title]}] end);

def section_html:
  if .skipped != null then
    if .first == .last then "<h3>\(.first). \(.title | @html)</h3><p class=\"note\">Not checked: \(.skipped | @html).</p>"
    else "<h3>\(.first). \(.titles[0] | @html) &ndash; \(.last). \(.titles[-1] | @html)</h3><p class=\"note\">Not checked: \(.skipped | @html). Checks skipped: \(.titles | join(", ") | @html).</p>" end
  else "<h3>\(.first). \(.title | @html)</h3>" + ([.tables[] | table(.)] | join("\n")) + ([.notes[] | "<p class=\"note\">\(@html)</p>"] | join("")) end;

. as $m
| "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">"
+ "<meta name=\"color-scheme\" content=\"light dark\"><title>MongoDB Health Check Report</title><style>\(css)</style></head><body><main>\n"
+ "<h1>MongoDB Health Check Report</h1>\n"
+ "<p class=\"sub\">Run time: \($meta.run_time | @html) &nbsp;|&nbsp; Servers checked: \($m.counts.total) (\($m.counts.ok) OK, \($m.counts.warn) WARN, \($m.counts.crit) CRITICAL) &nbsp;|&nbsp; Overall: \($m.worst | badge)</p>\n"
+ "<div class=\"card\"><h2>Summary</h2>" + table({cols: ["Server","Port open","Connected","Version","Role","Uptime","Worst status"], show_status: false, show_note: false, rows: []})
  | sub("</tbody>"; ([$m.servers[] | "<tr><td class=\"first\"><a href=\"#s\(.name | @base64 | gsub("="; ""))\">\(.name | @html)</a></td>"
      + "<td data-l=\"Port open\">\(.summary.port | badge)</td><td data-l=\"Connected\">\(.summary.connected | badge)</td>"
      + "<td data-l=\"Version\">\(.summary.version | @html)</td><td data-l=\"Role\">\(.summary.role | @html)</td><td data-l=\"Uptime\">\(.summary.uptime | @html)</td>"
      + "<td data-l=\"Worst status\">\(.worst | badge)</td></tr>"] | join("\n")) + "</tbody>")
+ "</div>\n"
+ ([$m.servers[] | "<div class=\"card \(.worst | cls)\" id=\"s\(.name | @base64 | gsub("="; ""))\"><div class=\"sh\"><h2>\(.name | @html)</h2>\(.worst | badge)</div>\n"
     + ([.sections | blocks[] | section_html] | join("\n")) + "</div>"] | join("\n"))
+ "\n<div class=\"card\"><h2>Thresholds used</h2><p class=\"note\">Read from <code>\($meta.conf | @html)</code></p>"
+ table({cols: ["Setting","Value","Meaning"], show_status: false, show_note: false, rows: [$meta.thresholds[] | {cells: ., status: "", note: ""}]})
+ "<h3>Output files</h3><ul class=\"paths\">" + ([$meta.outputs[] | "<li><code>\(@html)</code></li>"] | join("")) + "</ul></div>\n"
+ "<footer>mongo-health-check \($meta.version | @html). Read-only checks; nothing was changed on the servers.</footer></main></body></html>"
