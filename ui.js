// Drives Bodega through Accessibility for end-to-end checks. Needs Accessibility for the calling app.
// osascript -l JavaScript ui.js click <id> | select <id> [<id2> …] | type <id> <text> [submit] | read <id> | exists <id> | wait <id> [sec]
//                             | dialog <button title>   (presses a button in the confirmation dialog)
//                             | close-window            (Cmd-W; the close button is not found while the app is busy)
// One copy at a time: System Events resolves every control by the name "Bodega", so it would drive the first copy.
function run(argv) {
  var se = Application("System Events");
  var proc = se.processes.byName("Bodega");
  if (se.processes.whose({ name: "Bodega" }).length > 1) throw new Error("several Bodega copies are running: quit all but one");
  var cmd = argv[0], id = argv[1];

  function ident(el) { try { return el.attributes.byName("AXIdentifier").value(); } catch (e) { return null; } }
  function find(target) {
    // Depth-first with early exit, sheets first; skip columns/scroll bars (they repeat every cell).
    // Update-sheet controls are only looked for in sheets: walking the 200+ row table takes minutes.
    var sheetOnly = /^upgrade-/.test(target);
    var roots = [];
    proc.windows().forEach(function (w) { try { w.sheets().forEach(function (s) { roots.push(s); }); } catch (e) {} });
    // Toolbars before the window: the window's own walk reaches the table first.
    if (!sheetOnly) proc.windows().forEach(function (w) { try { w.toolbars().forEach(function (t) { roots.push(t); }); } catch (e) {} });
    if (!sheetOnly) proc.windows().forEach(function (w) { roots.push(w); });
    function dfs(el) {
      var id = ident(el);
      if (id === target) return el;
      // The toolbar search field (.searchable) cannot be given an id: it answers to "filter-field".
      if (target === "filter-field" && !id) { try { if (el.role() === "AXTextField" && el.subrole() === "AXSearchField") return el; } catch (e) {} }
      var kids; try { kids = el.uiElements(); } catch (e) { return null; }
      var later = [];  // tables last: their rows take the longest to walk, and most ids are outside them
      for (var i = 0; i < kids.length; i++) {
        var r = ""; try { r = kids[i].role(); } catch (e) {}
        if (r === "AXColumn" || r === "AXScrollBar") continue;
        if (r === "AXTable" || r === "AXOutline" || r === "AXScrollArea") { later.push(kids[i]); continue; }
        var hit = dfs(kids[i]);
        if (hit) return hit;
      }
      for (var j = 0; j < later.length; j++) { var h = dfs(later[j]); if (h) return h; }
      return null;
    }
    for (var j = 0; j < roots.length; j++) { var hit = dfs(roots[j]); if (hit) return hit; }
    return null;
  }
  function need(target) {
    var el = find(target);
    if (!el) throw new Error("not found: " + target);
    return el;
  }

  if (cmd === "click") {
    var b = need(id);
    if (!b.enabled()) throw new Error("disabled: " + id);
    b.actions.byName("AXPress").perform();
    return "clicked " + id;
  }
  if (cmd === "type") {
    var f = need(id);
    proc.frontmost = true;
    f.focused = true;
    delay(0.2);
    f.value = argv[2];  // set the value directly: keystrokes would be changed by Caps Lock
    delay(0.2);
    if (argv[3] === "submit") se.keyCode(36);
    return "typed into " + id + ": " + f.value();
  }
  if (cmd === "select") {  // sidebar or table rows: resolves all targets in one tree walk
    var targets = argv.slice(1);
    if (!targets.length) throw new Error("select requires at least one id");
    var found = {}, remaining = 0;
    targets.forEach(function (t) { if (!(t in found)) { found[t] = null; remaining++; } });
    var roots = [];
    proc.windows().forEach(function (w) { roots.push(w); });
    function collectRows(el) {
      var cur = ident(el);
      if (cur && (cur in found) && !found[cur]) {
        found[cur] = el;
        remaining--;
        if (remaining === 0) return true;
      }
      var kids; try { kids = el.uiElements(); } catch (e) { return false; }
      var later = [];
      for (var i = 0; i < kids.length; i++) {
        var r = ""; try { r = kids[i].role(); } catch (e) {}
        if (r === "AXColumn" || r === "AXScrollBar") continue;
        if (r === "AXTable" || r === "AXOutline" || r === "AXScrollArea") { later.push(kids[i]); continue; }
        if (collectRows(kids[i])) return true;
      }
      for (var j = 0; j < later.length; j++) { if (collectRows(later[j])) return true; }
      return false;
    }
    for (var rIdx = 0; rIdx < roots.length && remaining > 0; rIdx++) collectRows(roots[rIdx]);
    var rows = targets.map(function (t) {
      var row = found[t];
      if (!row) throw new Error("not found: " + t);
      while (row.role() !== "AXRow") row = row.attributes.byName("AXParent").value();
      return row;
    });
    try {
      var owner = rows[0].attributes.byName("AXParent").value();
      owner.attributes.byName("AXSelectedRows").value = rows;
    } catch (e) {
      rows.forEach(function (r) { r.selected = true; });
    }
    return "selected " + targets.join(", ");
  }
  if (cmd === "read") { var el = need(id); try { return String(el.value()); } catch (e) { return String(el.name()); } }
  if (cmd === "exists") { return find(id) ? "yes" : "no"; }
  if (cmd === "enabled") { return need(id).enabled() ? "enabled" : "disabled"; }
  if (cmd === "close-window") {
    proc.frontmost = true;
    delay(0.3);
    if (!proc.frontmost()) throw new Error("Bodega is not frontmost; Cmd-W would go to another app");
    se.keystroke("w", { using: "command down" });
    delay(0.5);
    return "windows left: " + proc.windows.length;
  }
  if (cmd === "sheet-text") {
    var texts = [];
    function collectText(el) {
      var r = ""; try { r = el.role(); } catch (e) {}
      if (r === "AXStaticText") { try { texts.push(String(el.value())); } catch (e) {} }
      var kids; try { kids = el.uiElements(); } catch (e) { return; }
      kids.forEach(function (k) { var kr = ""; try { kr = k.role(); } catch (e) {} if (kr !== "AXColumn" && kr !== "AXOutline" && kr !== "AXTable") collectText(k); });
    }
    proc.windows().forEach(function (w) { try { w.sheets().forEach(collectText); } catch (e) {} });
    return texts.join("\n");
  }
  if (cmd === "sheet-ids") {
    var ids = [];
    function collect(el) {
      var i = ident(el); if (i) ids.push(i);
      var kids; try { kids = el.uiElements(); } catch (e) { return; }
      kids.forEach(function (k) { var r = ""; try { r = k.role(); } catch (e) {} if (r !== "AXColumn" && r !== "AXScrollBar") collect(k); });
    }
    proc.windows().forEach(function (w) { try { w.sheets().forEach(collect); } catch (e) {} });
    return ids.join("\n");
  }
  if (cmd === "wait") {
    var limit = Date.now() + 1000 * parseFloat(argv[2] || "30");
    while (Date.now() < limit) { if (find(id)) return "appeared " + id; delay(0.5); }
    throw new Error("timeout waiting for " + id);
  }
  if (cmd === "dialog") {
    // Only sheets and non-main windows: the table rows have buttons with the same titles.
    var queue = [];
    proc.windows().forEach(function (w) {
      try { w.sheets().forEach(function (s) { queue.push(s); }); } catch (e) {}
      var n = null; try { n = w.name(); } catch (e) {}
      if (!n || n.indexOf("Bodega") !== 0) queue.push(w);  // main window: "Bodega – <section>"
    });
    while (queue.length) {
      var el = queue.shift(), title = null;
      try { title = el.title(); } catch (e) {}
      if (!title) try { title = el.name(); } catch (e) {}
      if (!title) try { title = el.description(); } catch (e) {}  // destructive buttons expose only this
      try { if (el.role() === "AXButton" && title === id) { el.actions.byName("AXPress").perform(); return "pressed " + id; } } catch (e) {}
      try { el.uiElements().forEach(function (k) { queue.push(k); }); } catch (e) {}
    }
    throw new Error("dialog button not found: " + id);
  }
  throw new Error("unknown command " + cmd);
}
