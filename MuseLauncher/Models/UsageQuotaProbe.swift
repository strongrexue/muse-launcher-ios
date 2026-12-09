import Foundation

/// Usage probe for one account, ported from the friend's Windows
/// UsageQuotaProbe.cs (script v1.3-launcher).
///
/// muse.ai has no public usage JSON API, so the probe opens the Settings →
/// Usage dialog in a hidden web view in the same browser environment as the
/// account (same data store / cookies / proxy) and reads the dialog's
/// innerText. The host calls `stepScript` every 800ms (max 45s); the probe
/// keeps its own state in `window.__museUsageProbe` and walks:
/// [data-testid="hatch-dock-more"] menu entry → [role=menuitem] Settings →
/// visible [role=dialog]/[aria-modal=true] text. Clicks use a full
/// pointer/mouse event sequence because Radix menus may ignore a bare
/// element.click(). Nothing here touches the user's visible page.
enum UsageQuotaProbe {
    static let scriptVersion = "1.4-launcher"
    static let pollIntervalMs = 800
    static let maxWaitMs = 45_000

    enum State: Equatable {
        case unknown, waiting, clickedMenu, clickedSettings, ready
    }

    struct Step {
        var state: State
        var text: String?
        var detail: String?
        /// The probe's own state string ("ready", "clicked-menu", ...),
        /// kept for failure diagnostics.
        var stateLabel: String
    }

    static let stepScript: String = #"""
(function () {
  'use strict';

  var SETTINGS_TEXTS = ['Settings', '設定', '设置'];
  var RE_USAGE_SECTION = /^(Usage|用量|使用量|使用情况|使用情況)$/m;
  var RE_USED_PCT = /(\d{1,3}(\.\d+)?\s*%\s*(used|已使用|已用)|(used|已使用|已用)\s*\d{1,3}(\.\d+)?\s*%)/i;
  var RE_QUOTA_CONTEXT = /(weekly|additional tokens|extra tokens|free plan|power plan|maximum plan|每周|每週|额外|額外|免费计划|免費計劃|重置|resets)/i;
  function hasQuotaText(text) {
    return RE_USED_PCT.test(text) && (RE_USAGE_SECTION.test(text) || RE_QUOTA_CONTEXT.test(text));
  }
  var MAX_TEXT = 20000;

  var probe = window.__museUsageProbe;
  if (!probe) {
    probe = window.__museUsageProbe = {
      step: 0, menuClicks: 0, settingsClicks: 0, shortcuts: 0, dialogScrolls: 0,
      lastMenuStep: -99, lastSettingsStep: -99, lastShortcutStep: -99
    };
  }
  probe.step += 1;

  function norm(s) { return (s || '').replace(/\s+/g, ' ').trim(); }

  function isSettingsText(s) {
    var text = norm(s);
    for (var i = 0; i < SETTINGS_TEXTS.length; i++) {
      if (text === SETTINGS_TEXTS[i]) return true;
    }
    return false;
  }

  function isVisible(el) {
    if (!el || !el.isConnected || !el.getClientRects) return false;
    if (el.disabled || el.getAttribute('aria-disabled') === 'true') return false;
    var r = el.getBoundingClientRect();
    if (!r || r.width <= 0 || r.height <= 0) return false;
    var node = el;
    while (node && node.nodeType === 1) {
      var cs = null;
      try { cs = window.getComputedStyle(node); } catch (e) { cs = null; }
      if (cs && (cs.display === 'none' || cs.visibility === 'hidden')) return false;
      if (node.hasAttribute && (node.hasAttribute('hidden') || node.getAttribute('aria-hidden') === 'true')) return false;
      node = node.parentElement;
    }
    return true;
  }

  function result(state, text, detail) {
    var payload = { v: 1, state: state };
    if (typeof text === 'string') payload.text = text.slice(0, MAX_TEXT);
    if (typeof detail === 'string' && detail) payload.detail = detail;
    return JSON.stringify(payload);
  }

  function canAttempt(count, max, lastStep, cooldown) {
    return count < max && probe.step - lastStep >= cooldown;
  }

  // Radix 菜单对裸 element.click() 可能无反应：派发带中心坐标的完整指针序列。
  function dispatchPointerClick(el) {
    var r = el.getBoundingClientRect();
    var x = r.left + r.width / 2;
    var y = r.top + r.height / 2;
    var types = ['pointerdown', 'mousedown', 'pointerup', 'mouseup', 'click'];
    for (var i = 0; i < types.length; i++) {
      var type = types[i];
      var down = type === 'pointerdown' || type === 'mousedown';
      var init = {
        bubbles: true, cancelable: true, composed: true, view: window,
        clientX: x, clientY: y,
        screenX: (window.screenX || 0) + x, screenY: (window.screenY || 0) + y,
        button: 0, buttons: down ? 1 : 0,
        pointerId: 1, pointerType: 'mouse', isPrimary: true
      };
      var event;
      if (type.indexOf('pointer') === 0 && typeof PointerEvent === 'function') {
        event = new PointerEvent(type, init);
      } else {
        event = new MouseEvent(type, init);
      }
      el.dispatchEvent(event);
      if (type === 'mousedown' && el.focus) {
        try { el.focus({ preventScroll: true }); } catch (e) { try { el.focus(); } catch (ignored) {} }
      }
    }
  }

  function clickElement(el) {
    try {
      dispatchPointerClick(el);
      return true;
    } catch (e) {
      try { el.click(); return true; } catch (ignored) { return false; }
    }
  }

  // 1) 对话框已打开：读可见 dialog/aria-modal 文本。innerText 可能漏掉折叠线以下的
  //    Usage 区（content-visibility/滚动容器），textContent 兜底；仍没有就点 General
  //    并滚动对话框内的可滚动容器，下一轮再读。
  var rawDialogs = document.querySelectorAll('[role="dialog"],[aria-modal="true"]');
  var sawDialog = false;
  for (var d = 0; d < rawDialogs.length; d++) {
    var dialog = rawDialogs[d];
    if (!isVisible(dialog)) continue;
    var nested = false;
    for (var nd = 0; nd < rawDialogs.length; nd++) {
      if (nd !== d && isVisible(rawDialogs[nd]) && rawDialogs[nd].contains(dialog)) nested = true;
    }
    if (nested) continue;
    sawDialog = true;
    var dialogText = dialog.innerText || '';
    if (hasQuotaText(dialogText)) {
      return result('ready', dialogText, 'dialog');
    }
    var textParts = [];
    var walker = document.createTreeWalker(dialog, NodeFilter.SHOW_TEXT);
    var textNode;
    while ((textNode = walker.nextNode())) {
      var part = norm(textNode.nodeValue);
      if (part) textParts.push(part);
    }
    var dialogAllText = textParts.join('\n');
    if (hasQuotaText(dialogAllText)) {
      return result('ready', dialogAllText, 'dialog-textcontent');
    }
    probe.dialogFlags = 'len=' + dialogAllText.length
      + ' usage=' + (RE_USAGE_SECTION.test(dialogAllText) ? 1 : 0)
      + ' used=' + (RE_USED_PCT.test(dialogAllText) ? 1 : 0)
      + ' ctx=' + (RE_QUOTA_CONTEXT.test(dialogAllText) ? 1 : 0);
    if (probe.dialogScrolls < 6) {
      probe.dialogScrolls += 1;
      var generalTexts = ['General', '通用', '一般'];
      var navItems = dialog.querySelectorAll('button,[role="button"],[role="tab"],li,a');
      for (var g = 0; g < navItems.length; g++) {
        if (isVisible(navItems[g]) && generalTexts.indexOf(norm(navItems[g].textContent)) >= 0) {
          clickElement(navItems[g]);
          break;
        }
      }
      var scrollers = [dialog].concat([].slice.call(dialog.querySelectorAll('*')));
      var scrolled = false;
      for (var sc = 0; sc < scrollers.length; sc++) {
        var el = scrollers[sc];
        if (el.scrollHeight > el.clientHeight + 40 && el.clientHeight > 0) {
          el.scrollTop = Math.min(el.scrollHeight, el.scrollTop + el.clientHeight);
          scrolled = true;
        }
      }
      return result('waiting', null, scrolled ? 'dialog-scrolled' : 'dialog-general');
    }
  }
  if (sawDialog) return result('waiting', null,
    'dialog-no-usage-content ' + (probe.dialogFlags || 'len=0'));

  // Settings 也有可能以整页打开而不是对话框：这时页面正文里就有 Usage
  // 区。只当正文同时含 Usage 小节标题和已用百分比才认，避免把普通聊天
  // 页的文案误认成额度。
  var bodyText = (document.body && document.body.innerText) || '';
  if (RE_USAGE_SECTION.test(bodyText) && RE_USED_PCT.test(bodyText)) {
    return result('ready', bodyText, 'body');
  }

  // 2) 菜单已打开：在 menuitem 中找精确 Settings/設定/设置（自身或子 span/div，
  //    菜单项可能带 Ctrl+, 后缀）；兜底 [role=menu] 内 button/span/div 精确文案。
  var settingsTarget = null;
  var settingsDetail = 'menuitem';
  var menuItems = document.querySelectorAll('[role="menuitem"]');
  for (var i = 0; i < menuItems.length && !settingsTarget; i++) {
    var item = menuItems[i];
    if (!isVisible(item)) continue;
    if (isSettingsText(item.textContent)) {
      settingsTarget = item;
      break;
    }
    var children = item.querySelectorAll('span,div');
    for (var c = 0; c < children.length; c++) {
      if (isSettingsText(children[c].textContent)) {
        settingsTarget = item;
        break;
      }
    }
  }
  if (!settingsTarget) {
    var menuFallbacks = document.querySelectorAll('[role="menu"] button,[role="menu"] span,[role="menu"] div');
    var fallbackCandidates = [];
    for (var f = 0; f < menuFallbacks.length; f++) {
      var fallback = menuFallbacks[f];
      if (isVisible(fallback) && isSettingsText(fallback.textContent)) {
        var fr = fallback.getBoundingClientRect();
        fallbackCandidates.push({ el: fallback, area: fr.width * fr.height });
      }
    }
    fallbackCandidates.sort(function (a, b) { return a.area - b.area; });
    if (fallbackCandidates.length) {
      settingsTarget = fallbackCandidates[0].el;
      settingsDetail = 'menu-fallback';
    }
  }
  if (settingsTarget) {
    if (!canAttempt(probe.settingsClicks, 2, probe.lastSettingsStep, 3)) {
      return result('waiting', null,
        probe.settingsClicks >= 2 ? 'settings-click-exhausted' : 'settings-click-cooldown');
    }
    probe.settingsClicks += 1;
    probe.lastSettingsStep = probe.step;
    if (!clickElement(settingsTarget)) return result('waiting', null, 'settings-click-failed');
    return result('clicked-settings', null, settingsDetail);
  }
  if (probe.menuClicks > 0 && probe.step - probe.lastMenuStep < 3) {
    return result('waiting', null, 'menu-no-settings-item');
  }

  // 3) 菜单入口：优先 hatch-dock-more，兜底 aria-label 精确 Settings/設定/设置。
  var entry = null;
  var entryDetail = 'hatch-dock-more';
  var dockMore = document.querySelectorAll('[data-testid="hatch-dock-more"]');
  for (var e = 0; e < dockMore.length; e++) {
    if (isVisible(dockMore[e])) { entry = dockMore[e]; break; }
  }
  if (!entry) {
    var ariaCandidates = document.querySelectorAll('button,[role="button"]');
    for (var a = 0; a < ariaCandidates.length; a++) {
      var candidate = ariaCandidates[a];
      if (isVisible(candidate) && isSettingsText(candidate.getAttribute('aria-label'))) {
        entry = candidate;
        entryDetail = 'aria-settings-entry';
        break;
      }
    }
  }
  if (!entry) {
    // 兜底：aria-label / title 含 更多/More/菜单/Menu 的可见按钮（dock
    // 的 "更多" 入口在不同版本里 testid/label 可能不同）。
    var menuWords = ['更多', 'More', '菜单', 'Menu'];
    var wordButtons = document.querySelectorAll('button,[role="button"]');
    for (var w = 0; w < wordButtons.length; w++) {
      var wb = wordButtons[w];
      if (!isVisible(wb)) continue;
      var lab = (wb.getAttribute('aria-label') || '') + ' ' + (wb.getAttribute('title') || '');
      for (var wi = 0; wi < menuWords.length; wi++) {
        if (lab.indexOf(menuWords[wi]) >= 0) { entry = wb; entryDetail = 'menu-word-entry'; break; }
      }
      if (entry) break;
    }
  }
  if (entry && canAttempt(probe.menuClicks, 2, probe.lastMenuStep, 3)) {
    probe.menuClicks += 1;
    probe.lastMenuStep = probe.step;
    if (!clickElement(entry)) return result('waiting', null, 'menu-click-failed');
    return result('clicked-menu', null, entryDetail);
  }

  // 4) 快捷键兜底：先 Ctrl+,，隔几步再 Meta+,，避免同一步双发开关两次。
  if (probe.step >= 6 && probe.step - probe.lastMenuStep >= 3
      && canAttempt(probe.shortcuts, 2, probe.lastShortcutStep, 4)) {
    var useMeta = probe.shortcuts >= 1;
    probe.shortcuts += 1;
    probe.lastShortcutStep = probe.step;
    var target = document.activeElement || document.body || document;
    try {
      target.dispatchEvent(new KeyboardEvent('keydown', {
        key: ',', code: 'Comma', keyCode: 188, which: 188,
        ctrlKey: !useMeta, metaKey: useMeta, bubbles: true, cancelable: true
      }));
    } catch (err) {
      return result('waiting', null, 'shortcut-failed');
    }
    return result('waiting', null, useMeta ? 'shortcut-meta-comma' : 'shortcut-ctrl-comma');
  }

  return result('waiting', null, entry ? 'menu-no-settings-item' : 'no-menu-entry');
})();
"""#

    /// Parse one step-script return value. evaluateJavaScript hands the
    /// script's JSON string back as a String; anything else (or a ready
    /// state with no text) is nil.
    static func tryParseStepResult(_ raw: Any?) -> Step? {
        guard let jsonString = raw as? String,
              !jsonString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let data = jsonString.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stateRaw = obj["state"] as? String else { return nil }
        let state: State
        switch stateRaw {
        case "ready": state = .ready
        case "clicked-menu": state = .clickedMenu
        case "clicked-settings": state = .clickedSettings
        case "waiting": state = .waiting
        default: return nil
        }
        let text = obj["text"] as? String
        let detail = obj["detail"] as? String
        if state == .ready && (text == nil || text!.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            return nil
        }
        return Step(state: state, text: text, detail: detail, stateLabel: stateRaw)
    }
}
