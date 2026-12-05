# The decision of issue.sh, made from the JSON report of this run ($report) and the issues that the job's token
# opened ($pages): which issue is the Action's, what changed since it was last written, and what to write. It prints
# one object: action (none, create or update), number, title, body, comment (or null), state and state_reason (or
# null), listed (whether the issue lists every current finding afterwards) and summary (one line for the run).
#
# Arguments: $marker (the issue's first line), $bot (the token's login), $tag (the release with release-sbom, else
# empty), $sbom (the SBOM's file name), $branch, $today, $workflow, $run_url, and $max (rows in a table).

# Text from outside (the SBOM, OSV) goes in code spans, without what could end the span, break the table or start
# HTML; a mention inside a code span notifies nobody.
def clean: tostring | gsub("[[:cntrl:]`|<>]"; "") | gsub("^ +| +$"; "");
def code: clean | if . == "" then "" else "`" + . + "`" end;
# \z, not $: in jq, $ also matches before a last line break.
def idlink: if test("^[A-Za-z0-9._:-]+\\z") then "[\(.)](https://osv.dev/vulnerability/\(.))" else code end;

# The findings of the fail-on rule exploited: actively exploited, or a known malicious package, unless a person
# approved a "not affected" assessment (pending_review still counts, as FailOnPolicy.isUnresolved says).
def malicious: .kind == "vulnerability" and .details.malicious == true;
def counted: .status != "not_affected" and (.kind == "exploited" or malicious);
def compkey: .component.purl // ((.component.name // "") + "@" + (.component.version // ""));
def key: (.id | tostring) + " " + (compkey | tostring);
def key_id: .[0:(index(" ") // length)];
def key_component: .[((index(" ") // length) + 1):];

def what:
  if malicious then "known malicious package"
  else "actively exploited"
    + (.details.kevDateAdded
      | if type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}\\z") then ", in CISA's catalogue since \(.)" else "" end)
  end;
def todo:
  (if malicious then "Remove it, and check the machines that installed it."
   elif .fix.action == "upgrade" and ((.fix.to // "") | clean) != "" then "Upgrade to \(.fix.to | code)."
   else "No fixed version is known yet: follow the advisory, or remove or replace the component." end)
  + (if .status == "pending_review" then " A \"not affected\" entry for it waits for a person's approval." else "" end);
def component: if .component then [(.component.name // "" | code), (.component.version // "" | code)] | map(select(. != "")) | join(" ") else "" end;
def row: "| \(.id | tostring | idlink): \(what) | \(component) | \(todo) |";
# A finding that an earlier check listed and this incomplete run could not check: kept, from its key.
def carried_row: "| \(key_id | idlink): listed by an earlier check | \(key_component | code) | This run could not check it (the check was incomplete), so it stays listed. |";
def table($rows):
  "| Finding | Component | What to do |\n|---|---|---|\n" + ($rows[:$max] | join("\n"))
  + (if ($rows | length) > $max then "\n\nAnd \(($rows | length) - $max) more, in the run's JSON report." else "" end);

# The hidden state: what was checked and the keys listed. Each > and - is a JSON escape, so it cannot end the comment.
def state_line($state): "<!-- witnyx/check:state " + ($state | tojson | gsub(">"; "\\u003e") | gsub("-"; "\\u002d")) + " -->";
def read_state:
  (.body // "") | split("\n") | map(rtrimstr("\r") | select(startswith("<!-- witnyx/check:state ") and endswith(" -->")))
  | (last // null)
  | if . == null then null else ltrimstr("<!-- witnyx/check:state ") | rtrimstr(" -->") | (try fromjson catch null) end
  | if type == "object" and (.checked | type) == "string" and (.findings | type) == "array" and all(.findings[]; type == "string")
    then {checked, findings, noted: (if .noted == "closed" then "closed" else null end)}
    else {checked: null, findings: [], noted: null} end;

($report[0]) as $r
| (if $tag != "" then "release \($tag)" else "\($sbom) on \($branch)" end) as $checked
| (if $tag != "" then "release **\($tag | clean)**" else "\($sbom | code) on the branch \($branch | code)" end) as $checked_md
| ("Witnyx: actively exploited or malicious component in " + ($checked | clean)) as $title
| ([$r.findings[]? | select(counted)] | group_by(key) | map(.[0])) as $cur
| ($cur | map(key)) as $curkeys
| ($r.result.complete == true) as $complete
| ([($pages | add // [])[]
    | select(.pull_request == null and .user.login == $bot
             and (((.body // "") | split("\n") | .[0] // "" | rtrimstr("\r")) == $marker))]
   | sort_by(.number)) as $mine
| ($mine[0] // null) as $issue
| (if $issue then $issue | read_state else {checked: null, findings: [], noted: null} end) as $prev
| ($curkeys - $prev.findings) as $new
| (if $complete then $prev.findings - $curkeys else [] end) as $gone
| (if $complete then [] else $prev.findings - $curkeys end) as $carried
| ($curkeys + $carried) as $listed
| ($issue != null and $prev.checked != null and $prev.checked != $checked) as $moved
| (($cur | map(row)) + ($carried | map(carried_row))) as $rows
| ("**About this issue.** The workflow \($workflow | code) keeps this one issue current. It comments when a finding appears or goes away, or when it checks "
   + (if $tag != "" then "a newer release" else "another SBOM or branch" end)
   + ", and it closes the issue when none is left. If you close it, it stays closed until a finding it does not list appears. Last change: [this run](\($run_url)).") as $about
| (if $tag != "" then "Ship a release with the fix. The next check reads the new latest release."
   else "Upgrade or remove the component on the branch. The next check reads its SBOM again." end) as $ship
| ($marker + "\n"
   + (if $tag != "" then "The Witnyx check found components in \($checked_md) that need action now. It checked \($sbom | code), the SBOM attached to the release, on \($today)."
      else "The Witnyx check found components in \($checked_md) that need action now. It checked them on \($today)." end)
   + "\n\n" + table($rows) + "\n\n**What to do**\n\n"
   + "- " + $ship + "\n"
   + "- If the product cannot reach the vulnerable code, record that in `notAffected` in `.witnyx.yml` on the default branch, and have a person approve it. The next check leaves the finding out.\n"
   + "- About these findings: [actively exploited vulnerabilities](https://docs.witnyx.dev/findings/exploited), [known malicious packages](https://docs.witnyx.dev/findings/vulnerability#known-malicious-packages). Whether you must report one: [Report actively exploited vulnerabilities](https://docs.witnyx.dev/concepts/eu-cyber-resilience-act#report-actively-exploited-vulnerabilities).\n\n"
   + $about) as $open_text
| ($marker + "\n"
   + "The last Witnyx check, of \($checked_md) on \($today), found no actively exploited or known malicious component, so this issue is closed. It reopens when one appears.\n\n"
   + $about + "\n" + state_line({checked: $checked, findings: []})) as $closed_body
| def open_body($noted): $open_text + "\n" + state_line({checked: $checked, findings: $listed} + (if $noted then {noted: $noted} else {} end));
  # Why a finding of the last write is gone: approved, not in what is checked now, or no longer in the data.
  def gone_line:
    . as $k
    | ([$r.findings[]? | select(.status == "not_affected" and key == $k)] | length > 0) as $approved
    | "- \($k | key_id | idlink) in \($k | key_component | code): "
      + (if $approved then "assessed not affected in `.witnyx.yml`."
         elif $moved then "not in \($checked_md)."
         else "no longer listed by the data sources." end);
  def changes:
    [ (if $moved then (if $tag != "" then "Now checking release **\($tag | clean)**." else "Now checking \($sbom | code) on the branch \($branch | code)." end) else empty end),
      (if $moved and ($curkeys - $new | length) > 0
       then "**Still found:**\n\n" + ($curkeys - $new | map("- \(key_id | idlink) in \(key_component | code)") | join("\n"))
       else empty end),
      (if ($new | length) > 0 then "**New:**\n\n" + table([$cur[] | select(key as $k | $new | index($k)) | row]) else empty end),
      (if ($gone | length) > 0 then "**No longer found:**\n\n" + ($gone | map(gone_line) | join("\n")) else empty end) ]
    | join("\n\n");
  def note($text): $text + "\n\n[This run](\($run_url))";
  (($mine | length) > 1) as $dups
  | (if $dups then " Issues \($mine[1:] | map("#\(.number)") | join(", ")) also carry the marker; only #\($issue.number) is kept." else "" end) as $dupnote
  | if $issue == null then
      if ($cur | length) == 0 then
        {action: "none", listed: false, summary: "No actively exploited or known malicious finding, so no issue was opened."}
      else
        {action: "create", title: $title, body: open_body(null), listed: true,
         summary: "Opened an issue for \($cur | length) actively exploited or known malicious finding(s)."}
      end
    elif $issue.state == "open" then
      if ($listed | length) == 0 then
        if ($gone | length) > 0 then
          {action: "update", number: $issue.number, title: $title, body: $closed_body, state: "closed", state_reason: "completed",
           comment: note(changes + "\n\nNo actively exploited or known malicious component is left, so this issue is closed."),
           listed: false, summary: "No finding is left, so the issue was closed."}
        else
          {action: "none", number: $issue.number, listed: false, summary: "No actively exploited or known malicious finding; the issue lists none."}
        end
      elif ($new | length) == 0 and ($gone | length) == 0 and ($moved | not) then
        {action: "none", number: $issue.number, listed: true,
         summary: (if ($carried | length) > 0 then "The check was incomplete, so the issue was left as it is." else "No change since the issue was last written." end)}
      else
        {action: "update", number: $issue.number, title: $title, body: open_body(null), comment: note(changes),
         listed: true, summary: "The issue was updated, with a comment on what changed."}
      end
    else
      if ($listed | length) == 0 then
        if ($gone | length) > 0 then
          {action: "update", number: $issue.number, title: $title, body: $closed_body, comment: null,
           listed: false, summary: "No finding is left; the closed issue's record was brought up to date."}
        else
          {action: "none", number: $issue.number, listed: false, summary: "No actively exploited or known malicious finding; the issue is closed."}
        end
      elif ($new | length) > 0 then
        {action: "update", number: $issue.number, title: $title, body: open_body(null), state: "open", state_reason: "reopened",
         comment: note("Reopened: a finding that this issue did not list appeared.\n\n" + changes),
         listed: true, summary: "The closed issue was reopened for a new finding."}
      elif $prev.noted != "closed" then
        {action: "update", number: $issue.number, title: $title, body: open_body("closed"),
         comment: note("This issue was closed while \($checked_md) still has the findings it lists. They stay listed, and the issue stays closed: only a finding that it does not list reopens it. To clear a finding for good, ship a fix, or record an approved \"not affected\" entry in `.witnyx.yml`."),
         listed: true, summary: "The issue was closed by a person while findings remain; a comment records it."}
      elif ($gone | length) > 0 or $moved then
        {action: "update", number: $issue.number, title: $title, body: open_body("closed"), comment: null,
         listed: true, summary: "The closed issue's record was brought up to date; it stays closed."}
      else
        {action: "none", number: $issue.number, listed: true, summary: "No change; the issue stays closed, as a person closed it."}
      end
    end
  | . + {summary: (.summary + $dupnote)}
