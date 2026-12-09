# Shared jq helpers for mongo-health-check (formatting and status ordering).
def rank: {"CRITICAL":3,"WARN":2,"OK":1}[.] // 0;
def worst_of: (map(select(rank > 0)) | max_by(rank)) // "OK";
def commas: (floor | tostring) as $s
  | if ($s|length) <= 3 then $s else (($s[0:-3] | tonumber | commas) + "," + $s[-3:]) end;
def r1: (. * 10 | round) / 10 | tostring;
def bytes:
  if . == null then "-"
  elif . >= 1099511627776 then (. / 1099511627776 | r1) + " TB"
  elif . >= 1073741824 then (. / 1073741824 | r1) + " GB"
  elif . >= 1048576 then (. / 1048576 | r1) + " MB"
  elif . >= 1024 then (. / 1024 | r1) + " KB"
  else (tostring) + " B" end;
def dur:
  if . == null then "-" else floor as $s
  | ($s / 86400 | floor) as $d | (($s % 86400) / 3600 | floor) as $h | (($s % 3600) / 60 | floor) as $m
  | if $d > 0 then "\($d)d \($h)h \($m)m" elif $h > 0 then "\($h)h \($m)m" else "\($m)m" end end;
def durshort:
  if . == null then "-" else floor as $s
  | ($s / 86400 | floor) as $d | (($s % 86400) / 3600 | floor) as $h | (($s % 3600) / 60 | floor) as $m
  | if $d > 0 then "\($d)d \($h)h" elif $h > 0 then "\($h)h \($m)m" else "\($m)m" end end;
def tlocal: if . == null then "-" else (. / 1000 | floor | strflocaltime("%d %b %Y %H:%M:%S")) end;
def pct: (. * 10 | round) / 10 | tostring + "%";
