import Foundation

/// Muse task-state probe, ported from the friend's Android
/// TaskProbeHelper.java (script v1.3-launcher-external).
///
/// The probe is a self-contained page script: it wraps window.fetch and
/// EventSource to track in-flight reply streams, listens for Enter in the
/// composer and send-button clicks to learn when a task starts, watches the
/// DOM with a MutationObserver, and detects approval prompts (review words
/// in dialogs/panels) and completion (no DOM + no network activity for a
/// quiet period). It also detects tasks started on another device: it keeps
/// a baseline snapshot of the assistant messages and, when the snapshot
/// grows while this page is idle (with a start grace period, a settle
/// period, a quiet period and a minimum interval), reports an external task.
/// It only reads the page; it never changes the DOM. The only iOS change is
/// the emit channel: the Android version posts to chrome.webview /
/// window.MuseTask, this one posts to window.webkit.messageHandlers.museTask.
enum TaskProbe {
    static let scriptVersion = "1.4-launcher-external"

    static let coreScript: String = #"""
(function () {
  'use strict';

  var VERSION = '1.4-launcher-external';
  if (window.__museTaskProbe && window.__museTaskProbe.version === VERSION) {
    return;
  }
  if (window.__museTaskProbe && typeof window.__museTaskProbe.stop === 'function') {
    try { window.__museTaskProbe.stop(); } catch (e) {}
  }

  var POLL_MS = 1500;
  var MIN_ACTIVE_MS = 2500;
  var QUIET_COMPLETE_MS = 4500;
  var QUIET_FALLBACK_MS = 12000;
  var STREAM_STALE_MS = 30000;
  var IDLE_APPROVAL_DEBOUNCE_MS = 600;
  var EXTERNAL_START_GRACE_MS = 6000;
  var EXTERNAL_URL_GRACE_MS = 5000;
  var EXTERNAL_SETTLE_MS = 2000;
  var EXTERNAL_QUIET_MS = 3500;
  var EXTERNAL_MIN_INTERVAL_MS = 8000;
  var EXTERNAL_USER_SCROLL_GUARD_MS = 5000;
  var RE_STOP_BTN = /^(stop|stop generating|停止|停止生成|取消生成|abort)$/i;
  var RE_SEND_BTN = /(send|submit|发送|提交|重试|重新生成|regenerate|retry|arrow-up|paper-plane)/i;
  var RE_REVIEW_WORD = /^(允许|允许一次|仅允许一次|始终允许|总是允许|永远允许|始终允许此站点|总是允许此站点|审核|批准|allow|allow once|always allow|always allow this site|approve|review)$/i;
  var RE_IGNORE_URL = /\.(js|css|png|jpg|jpeg|webp|svg|woff2?|ico|map)(\?|$)|telemetry|analytics|beacon|metrics|heartbeat|favicon/i;

  var running = false;
  var pollTimer = null;
  var domObserver = null;
  var idleApprovalObserver = null;
  var idleCheckTimer = null;
  var idleCheckInterval = null;
  var taskActive = false;
  var taskStartedAt = 0;
  var currentTaskUrl = '';
  var currentTitle = '';
  var reviewReportedForTask = false;
  var inFlightStreams = 0;
  var lastStreamActivityAt = 0;
  var lastDomChangedAt = 0;
  var lastObservedUrl = '';
  var externalTask = false;
  var baselineUrl = '';
  var baselineSnapshot = null;
  var baselineReadyAt = 0;
  var externalCandidateSig = '';
  var externalCandidateSnapshot = null;
  var externalCandidateChangedAt = 0;
  var externalQuietTimer = null;
  var lastExternalCompletedSig = '';
  var lastExternalCompletedAt = 0;
  var lastUserScrollAt = 0;

  function norm(s) {
    return (s || '').replace(/\s+/g, ' ').trim();
  }

  function emit(payload) {
    if (!running || !payload || !payload.type) return;
    var msg = {
      __museTask: true,
      type: payload.type,
      url: payload.url || (window.location ? window.location.href : ''),
      title: payload.title || '',
      summary: payload.summary || ''
    };
    var raw = JSON.stringify(msg);
    try {
      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.museTask) {
        window.webkit.messageHandlers.museTask.postMessage(raw);
        return;
      }
    } catch (e) {}
  }

  function isMuseApiUrl(url) {
    if (!url || typeof url !== 'string') return false;
    if (RE_IGNORE_URL.test(url)) return false;
    if (url.charAt(0) === '/') return true;
    try {
      var u = new URL(url, window.location.href);
      var h = (u.hostname || '').toLowerCase();
      return h === 'muse.ai' || h.endsWith('.muse.ai') || h === 'meta.ai' || h.endsWith('.meta.ai');
    } catch (e) {
      return false;
    }
  }

  function proxyStreamReader(body) {
    if (!body || body.__museReaderWrapped || typeof body.getReader !== 'function') return;
    try {
      body.__museReaderWrapped = true;
      var origGetReader = body.getReader;
      body.getReader = function () {
        var reader = origGetReader.apply(this, arguments);
        if (!reader || reader.__museStreamProxied || typeof reader.read !== 'function') return reader;
        try {
          reader.__museStreamProxied = true;
          var active = true;
          inFlightStreams += 1;
          lastStreamActivityAt = Date.now();
          var finishReader = function () {
            if (!active) return;
            active = false;
            inFlightStreams = Math.max(0, inFlightStreams - 1);
            lastStreamActivityAt = Date.now();
          };
          var origRead = reader.read;
          reader.read = function () {
            lastStreamActivityAt = Date.now();
            return origRead.apply(this, arguments).then(function (res) {
              lastStreamActivityAt = Date.now();
              if (!res || res.done) finishReader();
              return res;
            }, function (err) {
              finishReader();
              throw err;
            });
          };
          if (typeof reader.cancel === 'function') {
            var origCancel = reader.cancel;
            reader.cancel = function () {
              finishReader();
              return origCancel.apply(this, arguments);
            };
          }
          if (typeof reader.releaseLock === 'function') {
            var origRelease = reader.releaseLock;
            reader.releaseLock = function () {
              finishReader();
              return origRelease.apply(this, arguments);
            };
          }
        } catch (e) {}
        return reader;
      };
    } catch (e) {}
  }

  function wrapNetworkOnce() {
    if (window.__museTaskNetWrapped) return;
    window.__museTaskNetWrapped = true;

    if (typeof window.fetch === 'function') {
      var origFetch = window.fetch;
      window.fetch = function (input, init) {
        var url = typeof input === 'string' ? input : (input && input.url) || '';
        var method = ((init && init.method) || (input && input.method) || 'GET').toUpperCase();
        var track = running && method === 'POST' && isMuseApiUrl(url);
        var headerDone = false;
        var finishHeader = function () {
          if (headerDone) return;
          headerDone = true;
          inFlightStreams = Math.max(0, inFlightStreams - 1);
          lastStreamActivityAt = Date.now();
        };
        if (track) {
          inFlightStreams += 1;
          lastStreamActivityAt = Date.now();
        }
        var p = origFetch.apply(this, arguments);
        if (!track) return p;
        return p.then(function (resp) {
          finishHeader();
          if (running && resp && resp.body) {
            proxyStreamReader(resp.body);
          }
          return resp;
        }, function (err) {
          finishHeader();
          throw err;
        });
      };
    }

    if (typeof window.EventSource === 'function') {
      var OrigES = window.EventSource;
      window.EventSource = function (url, cfg) {
        var es = new OrigES(url, cfg);
        if (running && isMuseApiUrl(String(url || ''))) {
          inFlightStreams += 1;
          lastStreamActivityAt = Date.now();
          var done = false;
          var finish = function () {
            if (done) return;
            done = true;
            inFlightStreams = Math.max(0, inFlightStreams - 1);
            lastStreamActivityAt = Date.now();
          };
          es.addEventListener('message', function () { lastStreamActivityAt = Date.now(); });
          es.addEventListener('error', finish);
          if (typeof es.close === 'function') {
            var origClose = es.close;
            es.close = function () {
              finish();
              return origClose.apply(this, arguments);
            };
          }
        }
        return es;
      };
      window.EventSource.prototype = OrigES.prototype;
    }
  }

  function composerValue(el) {
    if (!el) return '';
    if (el.tagName === 'TEXTAREA' || el.tagName === 'INPUT') return norm(el.value);
    return norm(el.textContent);
  }

  function findComposerNear(el) {
    var node = el;
    for (var d = 0; d < 6 && node && node.nodeType === 1; d++) {
      if (node.querySelector) {
        var box = node.querySelector('textarea, [contenteditable="true"], [role="textbox"]');
        if (box) return composerValue(box);
      }
      node = node.parentElement;
    }
    var fallback = document.querySelector('textarea, [contenteditable="true"][role="textbox"], [contenteditable="true"]');
    return composerValue(fallback);
  }

  function isVisibleControl(el) {
    if (!el || !el.isConnected || !el.getClientRects) return false;
    var r = el.getBoundingClientRect();
    if (!r || r.width <= 0 || r.height <= 0) return false;
    if (el.disabled || el.getAttribute('aria-disabled') === 'true') return false;
    return true;
  }

  function hasVisibleStopButton() {
    var btns = document.querySelectorAll('button, [role="button"]');
    for (var i = 0; i < btns.length; i++) {
      var b = btns[i];
      if (!isVisibleControl(b)) continue;
      var t = norm(b.textContent);
      var lbl = norm(b.getAttribute('aria-label') || b.getAttribute('title') || '');
      if ((t && RE_STOP_BTN.test(t)) || (lbl && RE_STOP_BTN.test(lbl))) return true;
    }
    return false;
  }

  function isVisibleElement(el) {
    if (!el || !el.isConnected || !el.getClientRects) return false;
    var r = el.getBoundingClientRect();
    return !!r && r.width > 0 && r.height > 0;
  }

  function hasAriaBusy() {
    var els = document.querySelectorAll('[aria-busy="true"]');
    for (var i = 0; i < els.length; i++) {
      if (isVisibleElement(els[i])) return true;
    }
    return false;
  }

  function hasWorkingStatus() {
    var els = document.querySelectorAll('[class*="status-avatar"]');
    for (var i = 0; i < els.length; i++) {
      if (!isVisibleElement(els[i])) continue;
      var t = norm(els[i].textContent);
      if (/努力工作中|工作中|思考中|制作中/.test(t) && t.indexOf('空闲中') < 0) return true;
    }
    return false;
  }

  function hasExternalWorkingSignal() {
    return hasVisibleStopButton() || hasAriaBusy() || hasWorkingStatus();
  }

  function hashText(s) {
    var h = 5381;
    var text = String(s || '');
    for (var i = 0; i < text.length; i++) h = ((h << 5) + h + text.charCodeAt(i)) | 0;
    return String(h >>> 0);
  }

  function assistantSnapshot() {
    var main = document.querySelector('main') || document.body;
    if (!main || !main.querySelectorAll) return { count: 0, totalLen: 0, lastText: '', lastLen: 0, sig: '0|0|0|' };
    var blocks = main.querySelectorAll('[data-message-author-role="assistant"], article');
    if (!blocks.length) blocks = main.querySelectorAll('[class*="message"]');
    if (!blocks.length) blocks = main.querySelectorAll('p');
    var texts = [];
    for (var i = 0; i < blocks.length; i++) {
      var t = norm(blocks[i].textContent);
      // A one-character reply ("在") is a real message: it must count, or
      // a short external reply is invisible to the snapshot and no task
      // is ever started for it. Only empty blocks are skipped.
      if (t.length < 1) continue;
      if (/^(空闲中|工作中|努力工作中|思考中)$/.test(t)) continue;
      texts.push(t);
    }
    var totalLen = 0;
    var from = Math.max(0, texts.length - 30);
    for (var j = from; j < texts.length; j++) totalLen += texts[j].length;
    var lastText = texts.length ? texts[texts.length - 1] : '';
    return {
      count: texts.length,
      totalLen: totalLen,
      lastText: lastText,
      lastLen: lastText.length,
      sig: texts.length + '|' + totalLen + '|' + lastText.length + '|' + hashText(lastText)
    };
  }

  function snapshotHasGrowth(base, next) {
    if (!base || !next || base.sig === next.sig) return false;
    if (next.count > base.count) return true;
    if (next.totalLen > base.totalLen + 12) return true;
    if (next.lastLen > base.lastLen + 12) return true;
    if (next.count === base.count && next.lastLen >= 6 && base.lastLen > 0
        && next.totalLen >= base.totalLen && next.lastText !== base.lastText
        && next.lastText.indexOf(base.lastText.slice(0, Math.min(40, base.lastLen))) !== 0) return true;
    return false;
  }

  function clearExternalCandidate() {
    externalCandidateSig = '';
    externalCandidateSnapshot = null;
    externalCandidateChangedAt = 0;
    if (externalQuietTimer) { clearTimeout(externalQuietTimer); externalQuietTimer = null; }
  }

  function resetExternalBaseline(href, graceMs) {
    baselineUrl = href || (window.location ? window.location.href : '');
    baselineSnapshot = assistantSnapshot();
    baselineReadyAt = Date.now() + Math.max(0, graceMs || 0);
    clearExternalCandidate();
  }

  function hasVisibleApprovalPrompt() {
    var arrows = document.querySelectorAll('button[aria-label*="更多允许选项"], button[aria-label*="more allow" i]');
    for (var a = 0; a < arrows.length; a++) {
      if (isVisibleControl(arrows[a])) return true;
    }
    var cards = document.querySelectorAll('[role="group"][aria-label*="批准请求"], [role="group"][aria-label*="审批请求"], [role="group"][aria-label*="approval request" i], section[aria-label="需要审核"], section[aria-label*="Needs review" i]');
    for (var c = 0; c < cards.length; c++) {
      var cardBtns = cards[c].querySelectorAll('button, [role="button"]');
      for (var j = 0; j < cardBtns.length; j++) {
        if (isVisibleControl(cardBtns[j])) return true;
      }
    }
    var scopes = document.querySelectorAll('[role="dialog"], [role="alertdialog"], [class*="modal"], [class*="dialog"], [class*="panel"], [class*="approval"], [class*="permission"], [class*="banner"]');
    for (var s = 0; s < scopes.length; s++) {
      var btns = scopes[s].querySelectorAll('button, [role="button"]');
      for (var i = 0; i < btns.length; i++) {
        var b = btns[i];
        if (!isVisibleControl(b)) continue;
        var t = norm(b.textContent).replace(/[▾⌄▼∨⌵▽]/g, '').trim();
        if (t && RE_REVIEW_WORD.test(t)) return true;
      }
    }
    // Broad fallback: any visible button whose text CONTAINS an approval
    // word. The real dialog may not be a dialog/modal/panel, and its
    // button may carry extra words ("允许并继续", "允许此操作"). Only
    // 允许/批准/allow/approve are matched as substrings here: bare
    // 审核/review stay exact-match-only above, so a persistent "审核"
    // action button cannot fake an approval. Reject/cancel buttons are
    // never approval.
    var RE_APPROVAL_PART = /(允许|批准|allow|approve)/i;
    var RE_REJECT_PART = /(拒绝|取消|deny|cancel|reject)/i;
    var allBtns = document.querySelectorAll('button, [role="button"]');
    for (var k = 0; k < allBtns.length; k++) {
      var ab = allBtns[k];
      if (!isVisibleControl(ab)) continue;
      var at = norm(ab.textContent).replace(/[▾⌄▼∨⌵▽]/g, '').trim();
      if (at && RE_APPROVAL_PART.test(at) && !RE_REJECT_PART.test(at)) return true;
    }
    return false;
  }

  function extractLastSnippet() {
    var main = document.querySelector('main') || document.body;
    if (!main || !main.querySelectorAll) return '';
    var blocks = main.querySelectorAll('article, [data-message-author-role="assistant"], [class*="assistant"], [class*="message"], p');
    for (var i = blocks.length - 1; i >= 0; i--) {
      var t = norm(blocks[i].textContent);
      // Short replies count here too, so a one-character reply shows up
      // as the notification body instead of falling back to "回复已完成".
      if (t && t.length >= 1 && t !== currentTitle) {
        return t.length > 80 ? t.slice(0, 80) : t;
      }
    }
    return '';
  }

  function stopActiveTracking() {
    if (pollTimer) { clearInterval(pollTimer); pollTimer = null; }
    if (domObserver) { try { domObserver.disconnect(); } catch (e) {} domObserver = null; }
  }

  function startActiveTracking() {
    if (!running) return;
    if (!pollTimer) {
      pollTimer = setInterval(poll, POLL_MS);
    }
    if (!domObserver && typeof MutationObserver === 'function') {
      try {
        var root = document.body || document.querySelector('main') || document.documentElement;
        if (root) {
          domObserver = new MutationObserver(function () {
            lastDomChangedAt = Date.now();
          });
          domObserver.observe(root, { childList: true, characterData: true, subtree: true });
        }
      } catch (e) {}
    }
  }

  function beginTask(promptTitle, isExternal) {
    var now = Date.now();
    var href = window.location ? window.location.href : '';
    taskActive = true;
    externalTask = !!isExternal;
    clearExternalCandidate();
    taskStartedAt = now;
    currentTaskUrl = href;
    currentTitle = norm(promptTitle).slice(0, 48) || (externalTask ? '其它设备发起的任务' : '新对话任务');
    reviewReportedForTask = false;
    lastObservedUrl = href;
    lastDomChangedAt = now;
    lastStreamActivityAt = now;
    startActiveTracking();
    emit({ type: 'started', url: href, title: currentTitle, summary: externalTask ? '其它设备发起，正在生成回复…' : '正在生成回复…' });
  }

  function beginExternalTask(alreadyQuiet) {
    beginTask('其它设备发起的任务', true);
    if (alreadyQuiet) {
      var now = Date.now();
      taskStartedAt = now - MIN_ACTIVE_MS;
      lastDomChangedAt = now - QUIET_COMPLETE_MS;
      lastStreamActivityAt = now - QUIET_COMPLETE_MS;
      poll();
    }
  }

  function onKeyDown(e) {
    if (!running || !e) return;
    if (e.key !== 'Enter' || e.shiftKey || e.isComposing) return;
    var target = e.target;
    if (!target || target.nodeType !== 1) return;
    var isComposer = target.tagName === 'TEXTAREA' || target.isContentEditable || target.getAttribute('role') === 'textbox';
    if (!isComposer) return;
    var txt = composerValue(target);
    if (!txt) return;
    beginTask(txt);
  }

  function onClick(e) {
    if (!running || !e || !e.target) return;
    var btn = e.target.closest ? e.target.closest('button, [role="button"], input[type="submit"]') : null;
    if (!btn || !isVisibleControl(btn)) return;
    var sig = [
      btn.type, btn.getAttribute('aria-label'), btn.getAttribute('title'),
      btn.getAttribute('data-testid'), norm(btn.textContent), String(btn.className || '')
    ].join(' ');
    if (btn.type === 'submit' || RE_SEND_BTN.test(sig)) {
      var txt = findComposerNear(btn);
      if (txt || /(重试|重新生成|regenerate|retry)/i.test(sig)) {
        beginTask(txt || currentTitle || '重新生成任务');
      }
    }
  }

  function scheduleExternalQuietCheck(delayMs) {
    if (externalQuietTimer) clearTimeout(externalQuietTimer);
    externalQuietTimer = setTimeout(function () {
      externalQuietTimer = null;
      checkIdleExternal(true);
    }, Math.max(50, delayMs || EXTERNAL_QUIET_MS));
  }

  function beginIdleReview() {
    var now = Date.now();
    var href = window.location ? window.location.href : '';
    taskActive = true;
    externalTask = true;
    clearExternalCandidate();
    taskStartedAt = now;
    currentTaskUrl = href;
    currentTitle = currentTitle || '等待审批';
    reviewReportedForTask = true;
    lastObservedUrl = href;
    lastDomChangedAt = now;
    lastStreamActivityAt = now;
    startActiveTracking();
    emit({ type: 'review', url: href, title: currentTitle, summary: '等待审核确认' });
  }

  function checkIdleExternal(fromQuietTimer) {
    if (!running || taskActive) return;
    var now = Date.now();
    var href = window.location ? window.location.href : '';
    if (!baselineSnapshot || href !== baselineUrl) {
      resetExternalBaseline(href, EXTERNAL_URL_GRACE_MS);
      scheduleExternalQuietCheck(EXTERNAL_URL_GRACE_MS + 50);
      return;
    }
    if (hasVisibleApprovalPrompt()) {
      beginIdleReview();
      return;
    }
    var working = hasExternalWorkingSignal();
    if (now < baselineReadyAt) {
      if (working) {
        scheduleExternalQuietCheck(baselineReadyAt - now + 50);
      } else {
        baselineSnapshot = assistantSnapshot();
        baselineReadyAt = Math.max(baselineReadyAt, now + EXTERNAL_SETTLE_MS);
        scheduleExternalQuietCheck(baselineReadyAt - now + 50);
      }
      return;
    }
    var snapshot = assistantSnapshot();
    if (working || (inFlightStreams > 0 && snapshotHasGrowth(baselineSnapshot, snapshot))) {
      beginExternalTask(false);
      return;
    }
    if (snapshot.sig === baselineSnapshot.sig) {
      clearExternalCandidate();
      return;
    }
    if (snapshot.sig === lastExternalCompletedSig) {
      baselineSnapshot = snapshot;
      clearExternalCandidate();
      return;
    }
    if (!snapshotHasGrowth(baselineSnapshot, snapshot)) {
      baselineSnapshot = snapshot;
      clearExternalCandidate();
      return;
    }
    if (now - lastUserScrollAt < EXTERNAL_USER_SCROLL_GUARD_MS
        && document.visibilityState !== 'hidden') {
      baselineSnapshot = snapshot;
      clearExternalCandidate();
      return;
    }
    if (externalCandidateSig !== snapshot.sig) {
      externalCandidateSig = snapshot.sig;
      externalCandidateSnapshot = snapshot;
      externalCandidateChangedAt = now;
      scheduleExternalQuietCheck(EXTERNAL_QUIET_MS);
      return;
    }
    var quietFor = now - externalCandidateChangedAt;
    var sinceCompleted = now - lastExternalCompletedAt;
    if (quietFor >= EXTERNAL_QUIET_MS && sinceCompleted >= EXTERNAL_MIN_INTERVAL_MS) {
      beginExternalTask(true);
      return;
    }
    var waitMs = Math.max(EXTERNAL_QUIET_MS - quietFor,
        EXTERNAL_MIN_INTERVAL_MS - sinceCompleted);
    scheduleExternalQuietCheck(waitMs + 50);
  }

  function scheduleIdleCheck() {
    if (!running || taskActive || idleCheckTimer) return;
    idleCheckTimer = setTimeout(function () {
      idleCheckTimer = null;
      checkIdleExternal(false);
    }, IDLE_APPROVAL_DEBOUNCE_MS);
  }

  function onIdleDomMutations(records) {
    if (!running || taskActive || !records) return;
    var relevant = false;
    for (var i = 0; i < records.length && !relevant; i++) {
      var rec = records[i];
      if (rec.type === 'characterData') {
        var textParent = rec.target && rec.target.parentElement;
        relevant = !!(textParent && textParent.closest && textParent.closest('main, [class*="status-avatar"]'));
      } else if (rec.type === 'attributes') {
        relevant = (rec.attributeName === 'aria-busy' || rec.attributeName === 'aria-label')
            && !!(rec.target && rec.target.closest && rec.target.closest('main, [class*="status-avatar"]'));
      } else if (rec.addedNodes) {
        for (var j = 0; j < rec.addedNodes.length; j++) {
          if (rec.addedNodes[j] && rec.addedNodes[j].nodeType === 1) {
            relevant = true;
            break;
          }
        }
      }
    }
    if (relevant) scheduleIdleCheck();
  }

  function onUserScrollGesture() {
    lastUserScrollAt = Date.now();
  }

  function onExternalUrlReset() {
    if (!running || taskActive) return;
    resetExternalBaseline(window.location ? window.location.href : '', EXTERNAL_URL_GRACE_MS);
    scheduleExternalQuietCheck(EXTERNAL_URL_GRACE_MS + 50);
  }

  function poll() {
    if (!running || !taskActive) return;
    var now = Date.now();
    var href = window.location ? window.location.href : '';

    if (inFlightStreams > 0 && (now - lastStreamActivityAt) >= STREAM_STALE_MS) {
      inFlightStreams = 0;
    }

    if (href && href !== lastObservedUrl) {
      lastObservedUrl = href;
      currentTaskUrl = href;
      emit({ type: 'progress', url: href, title: currentTitle, summary: '正在生成回复…' });
    }

    var approvalVisible = hasVisibleApprovalPrompt();
    if (approvalVisible) {
      if (!reviewReportedForTask) {
        reviewReportedForTask = true;
        emit({ type: 'review', url: href || currentTaskUrl, title: currentTitle, summary: '等待审核确认' });
      }
      return;
    }

    var stopVisible = hasVisibleStopButton() || hasAriaBusy() || hasWorkingStatus();
    if (stopVisible || inFlightStreams > 0) {
      if (reviewReportedForTask) {
        reviewReportedForTask = false;
        emit({ type: 'progress', url: href || currentTaskUrl, title: currentTitle, summary: '正在生成回复…' });
      }
      return;
    }

    var elapsed = now - taskStartedAt;
    var domQuiet = now - lastDomChangedAt;
    var netQuiet = now - lastStreamActivityAt;
    if (elapsed >= MIN_ACTIVE_MS && ((domQuiet >= QUIET_COMPLETE_MS && netQuiet >= 2500) || domQuiet >= QUIET_FALLBACK_MS)) {
      var doneUrl = href || currentTaskUrl;
      var doneTitle = currentTitle;
      var doneSnapshot = assistantSnapshot();
      taskActive = false;
      externalTask = false;
      currentTitle = '';
      reviewReportedForTask = false;
      lastExternalCompletedSig = doneSnapshot.sig;
      lastExternalCompletedAt = now;
      stopActiveTracking();
      resetExternalBaseline(doneUrl, EXTERNAL_SETTLE_MS);
      emit({ type: 'completed', url: doneUrl, title: doneTitle, summary: extractLastSnippet() || '回复已完成' });
    }
  }

  function start() {
    if (running) return;
    running = true;
    wrapNetworkOnce();
    document.addEventListener('keydown', onKeyDown, true);
    document.addEventListener('click', onClick, true);
    document.addEventListener('touchmove', onUserScrollGesture, true);
    document.addEventListener('wheel', onUserScrollGesture, true);
    window.addEventListener('popstate', onExternalUrlReset);
    window.addEventListener('hashchange', onExternalUrlReset);
    lastObservedUrl = window.location ? window.location.href : '';
    lastDomChangedAt = Date.now();
    resetExternalBaseline(lastObservedUrl, EXTERNAL_START_GRACE_MS);
    scheduleExternalQuietCheck(EXTERNAL_START_GRACE_MS + 50);
    // Periodic idle re-check: checkIdleExternal returns without
    // scheduling a follow-up when nothing changed, so after the first
    // check the idle path only re-runs on a DOM mutation. A reply that
    // arrived while a check was missed (throttled timers in a hidden
    // web view) would then sit undetected forever on a static page.
    // A 5s tick closes that gap; it is a no-op while a task is active.
    if (!idleCheckInterval) {
      idleCheckInterval = setInterval(function () {
        if (running && !taskActive) checkIdleExternal(false);
      }, 5000);
    }
    if (!idleApprovalObserver && typeof MutationObserver === 'function') {
      try {
        var root = document.documentElement || document.body;
        if (root) {
          idleApprovalObserver = new MutationObserver(onIdleDomMutations);
          idleApprovalObserver.observe(root, { childList: true, characterData: true, attributes: true, attributeFilter: ['aria-busy', 'aria-label'], subtree: true });
        }
      } catch (e) {}
    }
  }

  function stop() {
    if (!running) return;
    running = false;
    taskActive = false;
    externalTask = false;
    currentTitle = '';
    reviewReportedForTask = false;
    inFlightStreams = 0;
    clearExternalCandidate();
    document.removeEventListener('keydown', onKeyDown, true);
    document.removeEventListener('click', onClick, true);
    document.removeEventListener('touchmove', onUserScrollGesture, true);
    document.removeEventListener('wheel', onUserScrollGesture, true);
    window.removeEventListener('popstate', onExternalUrlReset);
    window.removeEventListener('hashchange', onExternalUrlReset);
    stopActiveTracking();
    if (idleApprovalObserver) { try { idleApprovalObserver.disconnect(); } catch (e) {} idleApprovalObserver = null; }
    if (idleCheckTimer) { clearTimeout(idleCheckTimer); idleCheckTimer = null; }
    if (idleCheckInterval) { clearInterval(idleCheckInterval); idleCheckInterval = null; }
  }

  window.__museTaskProbe = {
    version: VERSION,
    start: start,
    stop: stop,
    // Re-check right now (called by the pool's native timer for every
    // pooled web view, visible or not). Safe to call repeatedly: poll()
    // is a no-op when no task is active, and checkIdleExternal is a
    // no-op while a task is active.
    checkNow: function () { if (!running) return; poll(); checkIdleExternal(false); },
    isRunning: function () { return running; },
    stats: function () { return { running: running, taskActive: taskActive, externalTask: externalTask, inFlightStreams: inFlightStreams, version: VERSION }; }
  };
})();
"""#

    /// Inject the probe and start it. Idempotent: the script returns early
    /// when the same version is already installed.
    static func buildStartScript() -> String {
        coreScript + "\n;(function(){try{if(window.__museTaskProbe)window.__museTaskProbe.start();}catch(e){}})();"
    }

    static func buildStopScript() -> String {
        ";(function(){try{if(window.__museTaskProbe)window.__museTaskProbe.stop();}catch(e){}})();"
    }

    static func buildSyncScript(enabled: Bool) -> String {
        enabled ? buildStartScript() : buildStopScript()
    }

    /// Kick the already-injected probe to re-check right now (called by
    /// the pool's timer for every pooled web view, visible or not).
    /// No-op when the probe is not installed in that page.
    static let checkNowScript = "(function(){try{if(window.__museTaskProbe&&window.__museTaskProbe.checkNow)window.__museTaskProbe.checkNow();}catch(e){}})();"

    // MARK: - Task events

    struct ParsedTaskEvent {
        /// started | progress | review | completed
        var type: String
        var url: String
        var title: String
        var summary: String
    }

    /// Parse one probe event. The probe posts a JSON string; if it arrives
    /// double-encoded, unwrap once more (same as the Android parser).
    static func parseEventJson(_ raw: String?) -> ParsedTaskEvent? {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var parsed: Any?
        if let data = raw.data(using: .utf8) {
            parsed = try? JSONSerialization.jsonObject(with: data)
        }
        if let inner = parsed as? String, let data = inner.data(using: .utf8) {
            parsed = try? JSONSerialization.jsonObject(with: data)
        }
        guard let obj = parsed as? [String: Any],
              (obj["__museTask"] as? Bool) == true,
              let type = (obj["type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              ["started", "progress", "review", "completed"].contains(type) else { return nil }
        func str(_ key: String) -> String {
            (obj[key] as? String) ?? ""
        }
        return ParsedTaskEvent(type: type, url: str("url"), title: str("title"), summary: str("summary"))
    }

    /// Normalise a chat URL for dedupe keys: scheme + lowercase host +
    /// path, no query, no fragment, no default port, no trailing slash.
    /// Port of the Android TaskBoardStore.normalizeChatUrl.
    static func normalizeChatUrl(_ url: String?) -> String {
        guard let url, !url.trimmingCharacters(in: .whitespaces).isEmpty else { return "" }
        let trimmed = url.trimmingCharacters(in: .whitespaces)
        guard let parsed = URL(string: trimmed),
              let scheme = parsed.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              var host = parsed.host, !host.isEmpty else { return "" }
        host = host.lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return "" }
        var path = parsed.path
        if path.isEmpty {
            path = "/"
        } else if path.count > 1 {
            while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        }
        let port = parsed.port ?? -1
        let isDefaultPort = port < 0 || (scheme == "http" && port == 80) || (scheme == "https" && port == 443)
        let portPart = isDefaultPort ? "" : ":\(port)"
        return "\(scheme)://\(host)\(portPart)\(path)"
    }

    // MARK: - Continue handoff (Muse Switcher workflow)

    /// Read the current conversation as [{role, content}]. Port of Muse
    /// Switcher's exportConversationJs: message nodes first (deduped),
    /// falling back to the whole main text as one "page" message.
    static let exportConversationJs: String = #"""
  (() => {
    try {
      const nodes = Array.from(document.querySelectorAll('[data-message-author-role], [data-testid*="message" i], article'));
      const messages = [];
      const seen = new Set();
      for (const n of nodes) {
        const txt = (n.innerText || '').trim();
        if (!txt || txt.length < 2 || seen.has(txt)) continue;
        seen.add(txt);
        const role = n.getAttribute('data-message-author-role') || (n.matches('[data-testid*="user" i]') ? 'user' : 'assistant');
        messages.push({ role, content: txt });
      }
      if (!messages.length) {
        const main = document.querySelector('main') || document.body;
        const txt = (main && main.innerText ? main.innerText : '').trim();
        if (txt) messages.push({ role: 'page', content: txt });
      }
      return JSON.stringify({ ok: true, title: document.title || 'Muse Conversation', url: location.href, messages });
    } catch (err) {
      return JSON.stringify({ ok: false, error: String(err && (err.message || err)) });
    }
  })();
  """#

    /// Build the handoff text from an exportConversationJs result: the last
    /// 8 messages, "[ROLE]: content" each (content capped at 900 chars),
    /// total capped at 3600 chars, wrapped in the "carry the context"
    /// prompt. Returns nil when no message could be extracted. Port of
    /// Muse Switcher's continueConversationOnBestAccount text building.
    static func handoffText(fromExportJSON raw: String) -> String? {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let messages = obj["messages"] as? [[String: Any]] else { return nil }
        var chunks: [String] = []
        for message in messages.suffix(8) {
            let role = ((message["role"] as? String) ?? "message").uppercased()
            let content = ((message["content"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else { continue }
            chunks.append("[\(role)]: \(String(content.prefix(900)))")
        }
        guard !chunks.isEmpty else { return nil }
        let joined = String(chunks.joined(separator: "\n\n").prefix(3600))
        return """
        以下是我在上一个会话中正在进行的上下文，请直接承接并继续协助（无需重复总结背景）：

        \(joined)

        ---
        请确认已了解以上背景，接下来我继续提问：
        """
    }

    /// Set (or append to) the Muse composer's text and dispatch an input
    /// event so the page registers it. Uses the native value setter on
    /// textareas so React-style controlled inputs pick the change up.
    /// Port of Muse Switcher's buildInjectComposerJs (autoSubmit stays
    /// false: the user sends it themselves).
    static func buildInjectComposerJs(text: String, autoSubmit: Bool = false) -> String {
        let textJson = (try? JSONEncoder().encode(text)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        return #"""
        (() => {
          try {
            const text = \#(textJson);
            const autoSubmit = \#(autoSubmit ? "true" : "false");
            const list = Array.from(document.querySelectorAll('textarea, [contenteditable="true"], [role="textbox"]'))
              .filter((el) => !el.disabled && !el.readOnly && el.getBoundingClientRect().width >= 80);
            const el = list.sort((a, b) => b.getBoundingClientRect().bottom - a.getBoundingClientRect().bottom)[0];
            if (!el) return JSON.stringify({ ok: false, error: '未在当前页面找到 Muse 输入框' });
            el.focus();
            if (el.tagName === 'TEXTAREA' || el.tagName === 'INPUT') {
              const desc = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value');
              const cur = (el.value || '').trim();
              const next = cur ? (cur + '\n\n' + text) : text;
              if (desc && desc.set) desc.set.call(el, next); else el.value = next;
              el.dispatchEvent(new Event('input', { bubbles: true }));
            } else {
              const cur = (el.textContent || '').trim();
              el.textContent = cur ? (cur + '\n\n' + text) : text;
              el.dispatchEvent(new Event('input', { bubbles: true }));
            }
            if (autoSubmit) {
              setTimeout(() => {
                const btn = document.querySelector('button[aria-label*="发送"], button[aria-label*="Send" i], button[type="submit"]');
                if (btn && !btn.disabled) btn.click();
              }, 120);
            }
            return JSON.stringify({ ok: true });
          } catch (err) {
            return JSON.stringify({ ok: false, error: String(err && (err.message || err)) });
          }
        })();
        """#
    }

    /// Parse an inject-composer result: {"ok": true} or
    /// {"ok": false, "error": "..."}.
    static func parseInjectResult(_ raw: Any?) -> Bool {
        guard let text = raw as? String,
              let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (obj["ok"] as? Bool) == true
    }
}
