/* 每日日常记录：读取 daily-log.json 并渲染。
 * 数据 schemaVersion 2：
 * {
 *   schemaVersion: 2,
 *   updatedAt: "2026-12-04T06:15:00.000Z",
 *   keepDays: 30,
 *   source: "zenless-zone-zero-onedragon",
 *   health: { checkedAt, lastSuccessAt, lastError, failures, pending, stage, exitCode },
 *   logs: [{
 *     date: "2026-12-04", success: 1, fail: 0,
 *     accounts: [{ name: "实例 01", ok: true, start, durSec, failedApps, failureTypes, noApps }],
 *     runs: [{ name, start, end, status, durSec, failedApps, failureTypes, noApps }]
 *   }]
 * }
 */
(function () {
  'use strict';

  var WEEKDAYS = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];
  var STATUS_LABELS = {
    success: '成功', fail: '失败', running: '运行中', interrupted: '中断', unknown: '未完成'
  };
  var FAILURE_LABELS = {
    login: '登录失败', unknown_screen: '未知画面', interrupted: '运行中断',
    app: '应用失败', incomplete: '未完成', other: '其他失败', running: '运行中'
  };
  var FAILURE_ORDER = ['login', 'unknown_screen', 'interrupted', 'app', 'incomplete', 'other', 'running'];
  var INSTANCE_COLORS = ['#7c9cff', '#34d399', '#fbbf24', '#f472b6', '#60a5fa', '#c084fc'];
  var LOGIN_APPS = ['切换账号', '进入游戏', '打开并登录游戏'];

  var state = {
    data: null,
    shortcuts: null,
    range: 'all',
    instance: 'all',
    failOnly: false,
    from: '',
    to: '',
    loading: false,
    lastRefreshAt: null,
    error: null
  };

  /* ---------------- 工具 ---------------- */

  function esc(value) {
    return String(value == null ? '' : value)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;')
      .replace(/'/g, '&#39;');
  }

  function pad2(n) { return String(n).padStart(2, '0'); }

  function localDateStr(d) {
    return d.getFullYear() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate());
  }

  function parseDate(dateStr) {
    var parts = String(dateStr).split('-');
    return new Date(Number(parts[0]), Number(parts[1]) - 1, Number(parts[2]));
  }

  function addDays(d, n) {
    return new Date(d.getFullYear(), d.getMonth(), d.getDate() + n);
  }

  function fmtDateCN(dateStr) {
    var d = parseDate(dateStr);
    return (d.getMonth() + 1) + '月' + pad2(d.getDate()) + '日';
  }

  function fmtFullDateCN(dateStr) {
    var d = parseDate(dateStr);
    return d.getFullYear() + '年' + (d.getMonth() + 1) + '月' + d.getDate() + '日';
  }

  function fmtWeekday(dateStr) {
    return WEEKDAYS[parseDate(dateStr).getDay()];
  }

  function validDate(iso) {
    return iso && !isNaN(new Date(iso).getTime());
  }

  function fmtTime(iso) {
    if (!validDate(iso)) return '';
    var d = new Date(iso);
    return pad2(d.getHours()) + ':' + pad2(d.getMinutes());
  }

  function fmtTimeSec(iso) {
    if (!validDate(iso)) return '';
    var d = new Date(iso);
    return pad2(d.getHours()) + ':' + pad2(d.getMinutes()) + ':' + pad2(d.getSeconds());
  }

  function fmtDateTime(iso) {
    if (!validDate(iso)) return '';
    var d = new Date(iso);
    return d.getFullYear() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()) +
      ' ' + pad2(d.getHours()) + ':' + pad2(d.getMinutes());
  }

  function fmtDateTimeSec(iso) {
    if (!validDate(iso)) return '';
    return fmtDateTime(iso) + ':' + pad2(new Date(iso).getSeconds());
  }

  function fmtShortDateTime(iso) {
    if (!validDate(iso)) return '';
    var d = new Date(iso);
    return pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()) + ' ' + pad2(d.getHours()) + ':' + pad2(d.getMinutes());
  }

  function fmtDur(sec) {
    if (sec == null || isNaN(sec)) return '';
    var s = Math.max(0, Math.round(Number(sec)));
    var h = Math.floor(s / 3600);
    var m = Math.floor((s % 3600) / 60);
    var rest = s % 60;
    if (h) return h + ' 小时 ' + m + ' 分';
    if (m) return m + ' 分 ' + pad2(rest) + ' 秒';
    return rest + ' 秒';
  }

  function fmtDurShort(sec) {
    if (sec == null || isNaN(sec)) return '';
    var s = Math.max(0, Math.round(Number(sec)));
    var h = Math.floor(s / 3600);
    var m = Math.floor((s % 3600) / 60);
    var rest = s % 60;
    if (h) return h + '时' + pad2(m) + '分';
    if (m) return m + '分' + pad2(rest) + '秒';
    return rest + '秒';
  }

  function fmtAge(minutes) {
    if (minutes < 1) return '不到 1 分钟';
    if (minutes < 60) return Math.floor(minutes) + ' 分钟';
    if (minutes < 1440) {
      var h = Math.floor(minutes / 60);
      var m = Math.floor(minutes % 60);
      return h + ' 小时' + (m ? ' ' + m + ' 分钟' : '');
    }
    return Math.floor(minutes / 1440) + ' 天';
  }

  function fmtUpdated(iso) { return fmtDateTime(iso); }

  function accountName(acct) {
    return acct && (acct.name) ? String(acct.name) : '未知实例';
  }

  function statusLabel(status) {
    return STATUS_LABELS[status] || '未完成';
  }

  function isLoginApp(name) {
    return LOGIN_APPS.indexOf(String(name || '')) >= 0;
  }

  function getFailureTypes(run) {
    if (!run) return [];
    if (Array.isArray(run.failureTypes) && run.failureTypes.length) return run.failureTypes.slice();
    if (run.failureType) return [String(run.failureType)];
    var status = run.status;
    if (!status) {
      if (run.ok === true) status = 'success';
      else if (run.ok === false) status = 'fail';
    }
    if (status === 'interrupted') return ['interrupted'];
    if (status === 'unknown') return ['incomplete'];
    if (status === 'running') return ['running'];
    if (status === 'fail') {
      var types = [];
      var apps = run.failedApps || [];
      if (apps.length) types.push('app');
      if (apps.some(isLoginApp)) types.push('login');
      if (!apps.length) types.push(run.noApps ? 'incomplete' : 'other');
      return types;
    }
    return [];
  }

  function catBadge(type) {
    var label = FAILURE_LABELS[type] || type;
    return '<span class="cat-badge cat-' + esc(type) + '">' + esc(label) + '</span>';
  }

  function catBadges(run) {
    var types = getFailureTypes(run);
    return types.map(catBadge).join('');
  }

  function runEndIso(run) {
    if (!run) return '';
    if (run.end) return run.end;
    if (run.durSec != null && run.start) {
      var t = Date.parse(run.start);
      if (!isNaN(t)) return new Date(t + Number(run.durSec) * 1000).toISOString();
    }
    return '';
  }

  /* ---------------- 数据与筛选 ---------------- */

  function allLogs() {
    return (state.data && Array.isArray(state.data.logs)) ? state.data.logs : [];
  }

  function sortLogs(logs) {
    return logs.slice().sort(function (a, b) {
      return a.date < b.date ? 1 : (a.date > b.date ? -1 : 0);
    });
  }

  function getInstanceNames(logs) {
    var seen = {};
    (logs || []).forEach(function (day) {
      (day.accounts || []).forEach(function (a) { if (a && a.name) seen[a.name] = true; });
      (day.runs || []).forEach(function (r) { if (r && r.name) seen[r.name] = true; });
    });
    return Object.keys(seen).sort();
  }

  function normalizeDay(day, instance) {
    var accounts = (day.accounts || []).filter(function (a) {
      return a && (instance === 'all' || a.name === instance);
    });
    var runs = (day.runs || []).filter(function (r) {
      return r && (instance === 'all' || r.name === instance);
    });
    var success = 0, fail = 0;
    accounts.forEach(function (a) {
      if (a.ok === true) success += 1;
      else if (a.ok === false) fail += 1;
    });
    return {
      date: day.date, success: success, fail: fail,
      accounts: accounts, runs: runs, original: day
    };
  }

  function hasFailure(day) {
    if (Number(day.fail) > 0) return true;
    return (day.runs || []).some(function (r) {
      return r.status === 'fail' || r.status === 'interrupted' || r.status === 'unknown';
    });
  }

  function dayTotals(day) {
    var total = 0;
    var has = false;
    (day.accounts || []).forEach(function (a) {
      if (a && a.durSec != null && !isNaN(a.durSec)) {
        total += Number(a.durSec);
        has = true;
      }
    });
    return has ? total : null;
  }

  function getDateRange() {
    if (state.from || state.to) return { from: state.from || '', to: state.to || '', custom: true };
    if (state.range === 'all') return { from: '', to: '', custom: false };
    var n = Number(state.range);
    if (!n || isNaN(n)) return { from: '', to: '', custom: false };
    var end = new Date();
    var start = addDays(end, -(n - 1));
    return { from: localDateStr(start), to: localDateStr(end), custom: false };
  }

  function getFilteredLogs() {
    var logs = sortLogs(allLogs());
    var range = getDateRange();
    var out = [];
    logs.forEach(function (day) {
      if (range.from && day.date < range.from) return;
      if (range.to && day.date > range.to) return;
      var view = normalizeDay(day, state.instance);
      if (!view.accounts.length && !view.runs.length) return;
      if (state.failOnly && !hasFailure(view)) return;
      out.push(view);
    });
    return out;
  }

  function hasActiveFilters() {
    return state.range !== 'all' || state.instance !== 'all' || state.failOnly || state.from || state.to;
  }

  /* ---------------- 统计 ---------------- */

  function summary(day) {
    return ['running', 'interrupted', 'unknown'].map(function (s) {
      var n = (day.runs || []).filter(function (r) { return r.status === s; }).length;
      return n ? statusLabel(s) + ' ' + n : '';
    }).filter(Boolean).join(' · ');
  }

  function computeStats(logs) {
    var today = localDateStr(new Date());
    var newest = logs[0] || null;
    var stats = {
      todayText: '未运行', todayClass: 'dim', todaySub: '今天还没跑',
      streak: 0, rate: null, avg: null, totalDays: logs.length
    };

    if (newest) {
      if (newest.date === today) {
        var ok = Number(newest.success) || 0;
        var bad = Number(newest.fail) || 0;
        if (!ok && !bad) {
          stats.todayText = '未结算';
          stats.todaySub = summary(newest);
        } else if (bad > 0) {
          stats.todayText = '失败 ' + bad;
          stats.todayClass = 'bad';
          stats.todaySub = ok > 0 ? ('成功 ' + ok + ' 个实例') : '成功 0 个实例';
        } else {
          stats.todayText = '成功';
          stats.todayClass = 'ok';
          stats.todaySub = ok + ' 个实例 · ' + fmtDurShort(dayTotals(newest));
        }
        if ((ok || bad) && summary(newest)) stats.todaySub += ' · ' + summary(newest);
      } else if (newest.date === localDateStr(addDays(new Date(), -1))) {
        stats.todaySub = '今天还没跑 · 昨天已记录';
      }
    }

    // 连续全勤：从最新一条往回数，日期必须连续、且当天没有失败
    var byDate = {};
    logs.forEach(function (d) { byDate[d.date] = d; });
    var cursor = newest ? parseDate(newest.date) : null;
    while (cursor) {
      var key = localDateStr(cursor);
      var day = byDate[key];
      if (!day || Number(day.fail) > 0 || Number(day.success) <= 0) break;
      stats.streak += 1;
      cursor = addDays(cursor, -1);
    }

    var okSum = 0, failSum = 0, durSum = 0, durCnt = 0;
    logs.forEach(function (day) {
      okSum += Number(day.success) || 0;
      failSum += Number(day.fail) || 0;
      (day.accounts || []).forEach(function (a) {
        if (a && a.durSec != null && !isNaN(a.durSec)) {
          durSum += Number(a.durSec);
          durCnt += 1;
        }
      });
    });
    if (okSum + failSum > 0) stats.rate = okSum / (okSum + failSum);
    if (durCnt > 0) stats.avg = durSum / durCnt;
    return stats;
  }

  /* ---------------- 渲染：健康状态 ---------------- */

  function renderHealth(data) {
    var updatedAt = data && data.updatedAt;
    var ageMin = validDate(updatedAt) ? (Date.now() - new Date(updatedAt).getTime()) / 60000 : NaN;
    var h = (data && data.health) || {};
    var autoOk = null;
    if (h && (typeof h.exitCode !== 'undefined' || h.stage)) {
      autoOk = String(h.exitCode) === '0' && Number(h.failures || 0) === 0 && !h.pending && h.stage === 'synced';
      if (h.lastError) autoOk = false;
    }

    var level = 'ok';
    var title = '数据正常';
    if (isNaN(ageMin)) { level = 'bad'; title = '数据时间无效'; }
    else if (ageMin >= 120) { level = 'bad'; title = '数据可能已停止更新，请检查本机任务'; }
    else if (ageMin >= 30) { level = 'warn'; title = '数据已 ' + fmtAge(ageMin) + '未更新'; }
    if (autoOk === false) { level = 'bad'; title = '自动发布异常'; }

    var panel = document.getElementById('health-panel');
    panel.dataset.level = level;
    document.getElementById('health-dot').className = 'health-dot ' + level;
    document.getElementById('health-title').textContent = title;
    document.getElementById('health-summary').textContent =
      (validDate(updatedAt) ? fmtTime(updatedAt) + ' 更新' : '无更新时间') +
      ' · 自动发布' + (autoOk === true ? '正常' : autoOk === false ? '异常' : '未知');

    document.getElementById('health-collected').textContent = validDate(updatedAt) ? fmtDateTime(updatedAt) : '—';
    document.getElementById('health-pushed').textContent = validDate(h.lastSuccessAt) ? fmtDateTime(h.lastSuccessAt) : '—';
    document.getElementById('health-publish').textContent = autoOk === true ? '正常' : autoOk === false ? '异常' : '未知';
    document.getElementById('health-error').textContent = h.lastError ? String(h.lastError) : '无';
    document.getElementById('health-refresh-at').textContent = state.lastRefreshAt ? fmtDateTimeSec(state.lastRefreshAt) : '—';
  }

  function updateRefreshButton() {
    var btn = document.getElementById('refresh-btn');
    if (!btn) return;
    btn.disabled = state.loading;
    btn.textContent = state.loading ? '刷新中…' : '刷新数据';
  }

  /* ---------------- 渲染：最近一次运行 ---------------- */

  function renderLatest(data) {
    var card = document.getElementById('latest-card');
    var logs = sortLogs((data && data.logs) || []);
    if (!logs.length) { card.hidden = true; return; }
    card.hidden = false;
    var day = logs[0];
    var total = dayTotals(day);
    var accounts = day.accounts || [];
    var names = [];
    accounts.forEach(function (a) { if (a && a.name && names.indexOf(a.name) < 0) names.push(a.name); });
    if (!names.length) {
      (day.runs || []).forEach(function (r) { if (r && r.name && names.indexOf(r.name) < 0) names.push(r.name); });
    }
    var failedApps = [];
    accounts.forEach(function (a) {
      (a.failedApps || []).forEach(function (app) { if (failedApps.indexOf(app) < 0) failedApps.push(app); });
    });

    var resultEl = document.getElementById('latest-result');
    var ok = Number(day.success) || 0;
    var bad = Number(day.fail) || 0;
    if (bad > 0) { resultEl.textContent = '有失败'; resultEl.className = 'bad'; }
    else if (ok > 0) { resultEl.textContent = '全部成功'; resultEl.className = 'ok'; }
    else { resultEl.textContent = '未结算'; resultEl.className = 'dim'; }

    document.getElementById('latest-date').textContent =
      fmtFullDateCN(day.date) + ' · ' + fmtWeekday(day.date);
    document.getElementById('latest-instances').textContent = names.length ? names.join(' · ') : '—';
    document.getElementById('latest-counts').textContent = '成功 ' + ok + ' · 失败 ' + bad;
    document.getElementById('latest-duration').textContent = total != null ? fmtDurShort(total) : '—';
    document.getElementById('latest-fail').textContent = failedApps.length
      ? ('失败应用：' + failedApps.join('、')) : '无失败应用';
    document.getElementById('latest-fail').className = 'latest-fail' + (failedApps.length ? ' has-fail' : '');
    document.getElementById('latest-meta').textContent =
      '共 ' + (day.runs || []).length + ' 次运行 · 数据更新于 ' + (validDate(data.updatedAt) ? fmtDateTime(data.updatedAt) : '—');
  }

  /* ---------------- 渲染：统计 ---------------- */

  function renderStats(logs) {
    var stats = computeStats(logs);
    var box = document.getElementById('stats');
    box.hidden = false;

    var todayEl = document.getElementById('stat-today');
    todayEl.textContent = stats.todayText;
    todayEl.className = 'stat-value ' + stats.todayClass;
    document.getElementById('stat-today-sub').textContent = stats.todaySub;

    document.getElementById('stat-streak').textContent = String(stats.streak);

    var rateEl = document.getElementById('stat-rate');
    if (stats.rate == null) {
      rateEl.textContent = '—';
      rateEl.className = 'stat-value dim';
    } else {
      rateEl.textContent = Math.round(stats.rate * 100) + '%';
      rateEl.className = 'stat-value ' + (stats.rate >= 1 ? 'ok' : (stats.rate < 0.5 ? 'bad' : ''));
    }
    document.getElementById('stat-rate-sub').textContent =
      '成功 ' + logs.reduce(function (n, d) { return n + (Number(d.success) || 0); }, 0) +
      ' / 共 ' + logs.length + ' 天';

    var avgEl = document.getElementById('stat-avg');
    if (stats.avg == null) {
      avgEl.textContent = '—';
      avgEl.className = 'stat-value dim';
    } else {
      avgEl.textContent = fmtDurShort(stats.avg);
      avgEl.className = 'stat-value';
    }
  }

  /* ---------------- 渲染：每日总耗时 ---------------- */

  function renderChart(logs) {
    var recent = logs.slice(0, 30).reverse();
    var card = document.getElementById('chart-card');
    if (!recent.length) { card.hidden = true; return; }
    card.hidden = false;
    document.getElementById('chart-title').textContent = '每日总耗时 · ' + recent.length + ' 天';

    var values = recent.map(function (d) { return dayTotals(d) || 0; });
    var max = Math.max.apply(null, values.concat([1]));

    var html = recent.map(function (day, i) {
      var total = values[i];
      var height = total > 0 ? Math.max(6, Math.round((total / max) * 100)) : 3;
      var bad = Number(day.fail) > 0;
      var d = parseDate(day.date);
      var label = pad2(d.getMonth() + 1) + '-' + pad2(d.getDate());
      var tip = fmtDateCN(day.date) + ' ' + fmtWeekday(day.date) + ' · ' +
        (total > 0 ? fmtDurShort(total) : '无数据') +
        (bad ? ' · 有失败' : '');
      return '<div class="chart-col' + (bad ? ' is-bad' : '') + '" title="' + esc(tip) + '">' +
        '<div class="chart-bar" style="height:' + height + '%"></div>' +
        '<span class="chart-x">' + esc(label) + '</span>' +
        '</div>';
    }).join('');

    document.getElementById('chart').innerHTML = html;
  }

  /* ---------------- 渲染：实例趋势 ---------------- */

  function renderInstanceChart(logs, names) {
    var days = logs.slice().sort(function (a, b) { return a.date < b.date ? -1 : (a.date > b.date ? 1 : 0); });
    if (!days.length || !names.length) return '';
    var W = 720, H = 230, left = 44, right = 16, top = 16, bottom = 32;
    var plotW = W - left - right, plotH = H - top - bottom;
    var maxSec = 0;
    names.forEach(function (name) {
      days.forEach(function (day) {
        (day.accounts || []).forEach(function (a) {
          if (a && a.name === name && a.durSec != null && !isNaN(a.durSec)) {
            maxSec = Math.max(maxSec, Number(a.durSec));
          }
        });
      });
    });
    var maxMin = Math.max(1, Math.ceil(maxSec / 60));
    var niceMax = Math.max(1, Math.ceil(maxMin / 5) * 5);
    function yOf(sec) { return top + plotH - (Number(sec) / 60 / niceMax) * plotH; }
    function xOf(i) { return days.length === 1 ? left + plotW / 2 : left + (i / (days.length - 1)) * plotW; }

    var parts = [];
    parts.push('<div class="chart-legend">' + names.map(function (name, i) {
      return '<span class="legend-item"><i style="background:' + INSTANCE_COLORS[i % INSTANCE_COLORS.length] + '"></i>' + esc(name) + '</span>';
    }).join('') + '</div>');
    parts.push('<div class="svg-wrap"><svg viewBox="0 0 ' + W + ' ' + H + '" width="100%" height="230" role="img" aria-label="每个实例每日耗时曲线">');

    // 网格与 Y 轴
    [0, 0.5, 1].forEach(function (ratio) {
      var y = top + plotH - ratio * plotH;
      parts.push('<line x1="' + left + '" y1="' + y + '" x2="' + (W - right) + '" y2="' + y + '" stroke="rgba(255,255,255,.08)" stroke-width="1"/>');
      parts.push('<text x="' + (left - 8) + '" y="' + (y + 4) + '" text-anchor="end" class="svg-axis">' + Math.round(niceMax * ratio) + '</text>');
    });
    parts.push('<text x="' + (left - 8) + '" y="' + (top - 4) + '" text-anchor="end" class="svg-axis">分钟</text>');

    // X 轴标签
    var labelIdx = [];
    if (days.length <= 6) {
      for (var i = 0; i < days.length; i++) labelIdx.push(i);
    } else {
      [0, Math.round((days.length - 1) / 4), Math.round((days.length - 1) / 2),
        Math.round(3 * (days.length - 1) / 4), days.length - 1].forEach(function (idx) {
        if (labelIdx.indexOf(idx) < 0) labelIdx.push(idx);
      });
    }
    labelIdx.sort(function (a, b) { return a - b; });
    labelIdx.forEach(function (idx) {
      var d = parseDate(days[idx].date);
      parts.push('<text x="' + xOf(idx) + '" y="' + (H - 10) + '" text-anchor="middle" class="svg-axis">' +
        pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()) + '</text>');
    });

    // 每个实例一条折线
    names.forEach(function (name, seriesIdx) {
      var color = INSTANCE_COLORS[seriesIdx % INSTANCE_COLORS.length];
      var points = [];
      days.forEach(function (day, idx) {
        var acct = null;
        (day.accounts || []).forEach(function (a) { if (a && a.name === name) acct = a; });
        if (!acct || acct.durSec == null || isNaN(acct.durSec)) return;
        points.push({ x: xOf(idx), y: yOf(acct.durSec), day: day, dur: Number(acct.durSec) });
      });
      if (!points.length) return;
      if (points.length > 1) {
        parts.push('<polyline fill="none" stroke="' + color + '" stroke-width="2.5" stroke-linejoin="round" stroke-linecap="round" points="' +
          points.map(function (p) { return p.x.toFixed(1) + ',' + p.y.toFixed(1); }).join(' ') + '"/>');
      }
      points.forEach(function (p) {
        parts.push('<circle cx="' + p.x.toFixed(1) + '" cy="' + p.y.toFixed(1) + '" r="3.4" fill="' + color + '" stroke="#0d0f14" stroke-width="1.2">' +
          '<title>' + esc(fmtDateCN(p.day.date) + ' · ' + name + ' · ' + fmtDurShort(p.dur)) + '</title></circle>');
      });
    });

    parts.push('</svg></div>');
    return parts.join('');
  }

  function renderTrends(logs) {
    var section = document.getElementById('trend-section');
    if (!logs.length) { section.hidden = true; return; }
    var names = getInstanceNames(logs);
    if (state.instance !== 'all') names = names.filter(function (n) { return n === state.instance; });
    if (!names.length) { section.hidden = true; return; }
    section.hidden = false;

    var infos = names.map(function (name) {
      var accts = [], runs = [];
      logs.forEach(function (day) {
        (day.accounts || []).forEach(function (a) { if (a && a.name === name) accts.push(a); });
        (day.runs || []).forEach(function (r) { if (r && r.name === name) runs.push(r); });
      });
      var ok = 0, bad = 0, durSum = 0, durCnt = 0, maxDur = 0;
      accts.forEach(function (a) {
        if (a.ok === true) ok += 1;
        else if (a.ok === false) bad += 1;
        if (a.durSec != null && !isNaN(a.durSec)) {
          var d = Number(a.durSec);
          durSum += d; durCnt += 1; maxDur = Math.max(maxDur, d);
        }
      });
      var lastRun = runs.slice().sort(function (a, b) { return a.start < b.start ? 1 : -1; })[0] || null;
      var rate = (ok + bad) ? Math.round((ok / (ok + bad)) * 100) : null;
      return {
        name: name, ok: ok, bad: bad, rate: rate,
        avg: durCnt ? durSum / durCnt : null,
        max: durCnt ? maxDur : null,
        lastRun: lastRun
      };
    });

    document.getElementById('instance-cards').innerHTML = infos.map(function (info) {
      var rateClass = info.rate == null ? 'dim' : (info.rate >= 95 ? 'ok' : (info.rate < 60 ? 'bad' : ''));
      var lastText = info.lastRun ? fmtShortDateTime(info.lastRun.start) : '—';
      var lastStatus = info.lastRun ? statusLabel(info.lastRun.status) : '';
      return '<div class="instance-card">' +
        '<div class="instance-head"><span class="instance-dot" style="background:' + INSTANCE_COLORS[names.indexOf(info.name) % INSTANCE_COLORS.length] + '"></span>' +
        '<strong>' + esc(info.name) + '</strong>' +
        '<span class="instance-rate ' + rateClass + '">' + (info.rate == null ? '成功率 —' : '成功率 ' + info.rate + '%') + '</span></div>' +
        '<div class="instance-metrics">' +
        '<div><span>平均耗时</span><b>' + (info.avg == null ? '—' : esc(fmtDurShort(info.avg))) + '</b></div>' +
        '<div><span>最长耗时</span><b>' + (info.max == null ? '—' : esc(fmtDurShort(info.max))) + '</b></div>' +
        '<div><span>最近运行</span><b>' + esc(lastText) + (lastStatus ? ' · ' + esc(lastStatus) : '') + '</b></div>' +
        '</div>' +
        '<div class="instance-sub">成功 ' + info.ok + ' · 失败 ' + info.bad + ' · 共 ' + (info.ok + info.bad) + ' 次</div>' +
        '</div>';
    }).join('');

    var withAvg = infos.filter(function (i) { return i.avg != null; });
    var diffEl = document.getElementById('instance-diff');
    if (withAvg.length >= 2) {
      var slow = withAvg.slice().sort(function (a, b) { return b.avg - a.avg; })[0];
      var fast = withAvg.slice().sort(function (a, b) { return a.avg - b.avg; })[0];
      var diff = slow.avg - fast.avg;
      diffEl.innerHTML = '<span class="diff-label">实例耗时差异</span> <strong>' + esc(slow.name) + '</strong> 平均最慢（' +
        esc(fmtDurShort(slow.avg)) + '），比最快的 <strong>' + esc(fast.name) + '</strong> 多 ' +
        esc(fmtDurShort(diff)) + (fast.avg > 0 ? '（+' + Math.round(diff / fast.avg * 100) + '%）' : '') + '。';
    } else if (withAvg.length === 1) {
      diffEl.textContent = '当前只显示一个实例：' + withAvg[0].name + '。';
    } else {
      diffEl.textContent = '当前筛选范围内没有可比较的耗时数据。';
    }

    document.getElementById('trend-hint').textContent =
      '按当前筛选 · ' + logs.length + ' 天 · ' + names.length + ' 个实例';
    document.getElementById('instance-chart').innerHTML = renderInstanceChart(logs, names);
  }

  /* ---------------- 渲染：筛选控件 ---------------- */

  function populateInstanceFilter() {
    var sel = document.getElementById('instance-filter');
    var names = getInstanceNames(allLogs());
    var current = state.instance;
    sel.innerHTML = '<option value="all">全部实例</option>' + names.map(function (n) {
      return '<option value="' + esc(n) + '">' + esc(n) + '</option>';
    }).join('');
    if (names.indexOf(current) < 0) { state.instance = 'all'; current = 'all'; }
    sel.value = current;
  }

  function syncFilterUI() {
    document.querySelectorAll('#range-filters button').forEach(function (btn) {
      btn.classList.toggle('active', state.range !== 'custom' && btn.dataset.range === state.range);
    });
    document.getElementById('fail-only').checked = !!state.failOnly;
    document.getElementById('date-from').value = state.from || '';
    document.getElementById('date-to').value = state.to || '';
    var clear = document.getElementById('clear-filters');
    clear.disabled = !hasActiveFilters();
  }

  function renderFilterSummary(logs) {
    var parts = [];
    var total = allLogs().length;
    if (!hasActiveFilters()) {
      parts.push('当前显示全部 ' + total + ' 天记录');
    } else {
      var range = getDateRange();
      if (state.from || state.to) {
        if (state.from && state.to && state.from > state.to) {
          parts.push('日期范围无效（开始晚于结束）');
        } else {
          parts.push('日期 ' + (state.from || '最早') + ' 至 ' + (state.to || '最新'));
        }
      } else if (state.range !== 'all') {
        parts.push('最近 ' + state.range + ' 天');
      }
      if (state.instance !== 'all') parts.push(state.instance);
      if (state.failOnly) parts.push('仅失败日期');
      parts.push('显示 ' + logs.length + ' 天');
    }
    var failedDays = logs.filter(hasFailure).length;
    if (logs.length) parts.push('其中失败日期 ' + failedDays + ' 天');
    document.getElementById('filter-summary').textContent = parts.join(' · ');
  }

  /* ---------------- 渲染：每日记录 ---------------- */

  function isRunRetried(day, run) {
    if (!day || !run) return false;
    return (day.runs || []).some(function (r) {
      return r && r.name === run.name && r.start > run.start;
    });
  }

  function isAccountRetried(day, acct) {
    if (!day || !acct) return false;
    return (day.runs || []).some(function (r) {
      return r && r.name === acct.name && r.start > acct.start;
    });
  }

  function dayFailureTypes(day) {
    var seen = {};
    (day.accounts || []).forEach(function (a) { getFailureTypes(a).forEach(function (t) { seen[t] = true; }); });
    (day.runs || []).forEach(function (r) { getFailureTypes(r).forEach(function (t) { seen[t] = true; }); });
    return FAILURE_ORDER.filter(function (t) { return seen[t]; });
  }

  function attempts(day) {
    var runs = day.runs || [];
    if (!runs.length) return '';
    if (runs.length === (day.accounts || []).length && !summary(day) && !hasFailure(day)) return '';
    return '<details class="attempts"><summary>运行明细 · ' + runs.length + ' 条</summary>' +
      runs.map(function (r) {
        var detail = r.status !== 'success'
          ? '<button class="link-btn" type="button" data-detail-day="' + esc(day.date) + '" data-detail-name="' + esc(r.name) +
            '" data-detail-start="' + esc(r.start) + '">查看详情</button>'
          : '';
        var apps = (r.failedApps || []).length ? '<span class="attempt-fail">' + esc((r.failedApps || []).join('、')) + '</span>' : '';
        return '<div class="attempt-row"><time>' + esc(fmtTime(r.start)) + '</time><span>' + esc(accountName(r)) +
          '</span><b class="' + esc(r.status) + '">' + esc(statusLabel(r.status)) + '</b>' +
          '<span class="attempt-cats">' + catBadges(r) + '</span>' + apps + detail + '</div>';
      }).join('') + '</details>';
  }

  function renderTimeline(day) {
    var runs = day.runs || [];
    if (!runs.length) return '';
    var events = [];
    runs.forEach(function (r) {
      var startMs = Date.parse(r.start);
      if (isNaN(startMs)) return;
      var prev = runs.filter(function (x) { return x.name === r.name && x.start < r.start; });
      var isRetry = prev.some(function (x) { return x.status !== 'success'; });
      events.push({
        ms: startMs, cls: 'start',
        text: '实例 ' + r.name.replace(/^实例\s*/, '') + (isRetry ? ' 自动补跑开始' : ' 开始')
      });
      var endIso = runEndIso(r);
      if (r.status === 'success' || r.status === 'fail') {
        if (endIso) events.push({
          ms: Date.parse(endIso), cls: r.status,
          text: '实例 ' + r.name.replace(/^实例\s*/, '') + ' ' + statusLabel(r.status) +
            (r.status === 'fail' && (r.failedApps || []).length ? ' · ' + (r.failedApps || []).join('、') : '')
        });
      } else if (r.status === 'interrupted') {
        if (endIso && endIso !== r.start) events.push({
          ms: Date.parse(endIso), cls: 'interrupted',
          text: '实例 ' + r.name.replace(/^实例\s*/, '') + ' 中断'
        });
        else events.push({
          ms: startMs, cls: 'interrupted',
          text: '实例 ' + r.name.replace(/^实例\s*/, '') + ' 中断（结束时间未知）'
        });
      } else if (r.status === 'unknown') {
        events.push({
          ms: startMs, cls: 'unknown',
          text: '实例 ' + r.name.replace(/^实例\s*/, '') + ' 未完成'
        });
      } else if (r.status === 'running') {
        events.push({
          ms: startMs, cls: 'running',
          text: '实例 ' + r.name.replace(/^实例\s*/, '') + ' 运行中'
        });
      }
    });
    events.sort(function (a, b) { return a.ms - b.ms; });
    if (!events.length) return '';
    return '<details class="timeline"' + (Number(day.fail) > 0 && runs.length <= 8 ? ' open' : '') +
      '><summary>运行时间线 · ' + events.length + ' 条事件</summary><ol class="timeline-list">' +
      events.map(function (e) {
        return '<li class="timeline-item ' + esc(e.cls) + '"><time>' + esc(fmtTime(new Date(e.ms).toISOString())) +
          '</time><span class="timeline-dot"></span><span class="timeline-text">' + esc(e.text) + '</span></li>';
      }).join('') + '</ol></details>';
  }

  function renderList(logs) {
    var today = localDateStr(new Date());
    var list = document.getElementById('daily-list');
    var empty = document.getElementById('daily-empty');

    if (!logs.length) {
      list.innerHTML = '';
      empty.hidden = false;
      empty.innerHTML = allLogs().length
        ? '没有符合当前筛选条件的记录。<br>试试调整日期范围、实例或清除筛选。'
        : '还没有任何记录。<br>跑完一次「一条龙」日常后，这里会自动出现。';
      return;
    }
    empty.hidden = true;

    list.innerHTML = logs.map(function (day) {
      var bad = Number(day.fail) > 0;
      var total = dayTotals(day);
      var cls = 'day-card' + (day.date === today ? ' is-today' : '') + (bad ? ' is-bad' : '');
      var pending = summary(day);
      var badges = '<span class="badge ok">成功 ' + (Number(day.success) || 0) + '</span>';
      if (bad) badges += '<span class="badge bad">失败 ' + Number(day.fail) + '</span>';
      var failedRuns = (day.runs || []).filter(function (r) { return r.status === 'fail'; }).length;
      if (failedRuns > Number(day.fail)) {
        badges += '<span class="badge bad-soft">失败尝试 ' + failedRuns + '</span>';
      }
      if (pending) badges += '<span class="badge pending">' + esc(pending) + '</span>';
      var cats = dayFailureTypes(day).map(catBadge).join('');

      var accounts = (day.accounts || []).map(function (a) {
        var ok = a && a.ok === true;
        var time = fmtTime(a && a.start);
        var dur = fmtDurShort(a && a.durSec);
        var meta = [time ? time + ' 开始' : '', dur].filter(Boolean).join(' · ');
        var failedApps = (a && a.failedApps) || [];
        var types = getFailureTypes(a);
        var retried = !ok && isAccountRetried(day, a);
        var detail = !ok
          ? '<button class="link-btn" type="button" data-detail-day="' + esc(day.date) + '" data-detail-name="' + esc(a.name) +
            '" data-detail-start="' + esc(a.start) + '">查看详情</button>'
          : '';
        return '<li class="acct ' + (ok ? 'ok' : 'fail') + '">' +
          '<span class="dot"></span>' +
          '<span>' + esc(accountName(a)) + '</span>' +
          (meta ? '<span class="meta">' + esc(meta) + '</span>' : '') +
          (failedApps.length ? '<span class="fail-apps">失败应用 ' + failedApps.length + ' 个：' + esc(failedApps.join('、')) + '</span>' : '') +
          (types.length ? '<span class="acct-cats">' + types.map(catBadge).join('') + '</span>' : '') +
          (retried ? '<span class="retry-badge">已自动补跑</span>' : '') +
          detail + '</li>';
      }).join('');

      return '<article class="' + cls + '">' +
        '<div class="day-head">' +
          '<span class="day-date">' + esc(fmtDateCN(day.date)) + '</span>' +
          '<span class="day-weekday">' + esc(fmtWeekday(day.date)) + '</span>' +
          badges +
          (cats ? '<span class="day-cats">' + cats + '</span>' : '') +
          (total != null ? '<span class="day-total">总耗时 ' + esc(fmtDurShort(total)) + '</span>' : '') +
        '</div>' +
        (accounts ? '<ul class="accounts">' + accounts + '</ul>' : '') +
        attempts(day) + renderTimeline(day) + '</article>';
    }).join('');
  }

  /* ---------------- 详情弹窗 ---------------- */

  function findRun(dayDate, name, start) {
    var day = null;
    allLogs().forEach(function (d) { if (d.date === dayDate) day = d; });
    if (!day) return null;
    var run = null;
    (day.runs || []).forEach(function (r) {
      if (r && r.name === name && r.start === start) run = r;
    });
    if (run) return { day: day, run: run };
    var acct = null;
    (day.accounts || []).forEach(function (a) {
      if (a && a.name === name && a.start === start) acct = a;
    });
    if (!acct) return null;
    return {
      day: day,
      run: {
        name: acct.name, start: acct.start, end: acct.end, status: acct.ok === true ? 'success' : 'fail',
        durSec: acct.durSec, failedApps: acct.failedApps, failureTypes: acct.failureTypes,
        noApps: acct.noApps
      }
    };
  }

  function detailRow(label, value) {
    return '<div class="detail-row"><span class="detail-label">' + esc(label) + '</span><span class="detail-value">' + esc(value) + '</span></div>';
  }

  function yesNo(value) { return value ? '是' : '否'; }

  function showDetail(dayDate, name, start) {
    var found = findRun(dayDate, name, start);
    var dialog = document.getElementById('detail-dialog');
    if (!found) {
      toast('找不到这条运行记录');
      return;
    }
    var day = found.day;
    var run = found.run;
    var types = getFailureTypes(run);
    var hasType = function (t) { return types.indexOf(t) >= 0; };
    var retried = isRunRetried(day, run);
    var endIso = runEndIso(run);
    var failedApps = run.failedApps || [];
    var typeLabels = types.map(function (t) { return FAILURE_LABELS[t] || t; });

    document.getElementById('detail-title').textContent = accountName(run) + ' · ' + statusLabel(run.status);
    var html = '<div class="detail-grid">' +
      detailRow('日志所属日期', day.date + ' · ' + fmtWeekday(day.date)) +
      detailRow('实例', accountName(run)) +
      detailRow('状态', statusLabel(run.status)) +
      detailRow('开始时间', fmtDateTime(run.start) || '—') +
      detailRow('结束时间', endIso ? fmtDateTime(endIso) : '未知') +
      detailRow('耗时', run.durSec != null ? fmtDur(run.durSec) : '—') +
      detailRow('失败应用数量', String(failedApps.length)) +
      detailRow('失败应用', failedApps.length ? failedApps.join('、') : '无') +
      detailRow('失败原因分类', typeLabels.length ? typeLabels.join(' / ') : '无') +
      detailRow('是否登录失败', yesNo(hasType('login'))) +
      detailRow('是否未知画面', yesNo(hasType('unknown_screen'))) +
      detailRow('是否运行中断', yesNo(run.status === 'interrupted' || hasType('interrupted'))) +
      detailRow('是否应用本身失败', yesNo(hasType('app'))) +
      detailRow('是否未完成', yesNo(run.status === 'unknown' || hasType('incomplete'))) +
      detailRow('是否已自动重试', retried ? '是（当日后续有补跑）' : '否') +
      detailRow('是否执行了应用', yesNo(!run.noApps)) +
      detailRow('数据生成时间', fmtDateTime(state.data && state.data.updatedAt) || '—') +
      '</div>';
    document.getElementById('detail-body').innerHTML = html;
    if (dialog.showModal) dialog.showModal();
    else dialog.setAttribute('open', '');
  }

  function showSummaryDialog(text) {
    var dialog = document.getElementById('detail-dialog');
    document.getElementById('detail-title').textContent = '最近一次运行摘要';
    document.getElementById('detail-body').innerHTML =
      '<pre class="summary-pre">' + esc(text) + '</pre>';
    if (dialog.showModal) dialog.showModal();
    else dialog.setAttribute('open', '');
  }

  /* ---------------- 快捷方式 ---------------- */

  function loadShortcuts() {
    return fetch('shortcuts.json?t=' + Date.now(), { cache: 'no-store' }).then(function (res) {
      if (!res.ok) throw new Error('HTTP ' + res.status);
      return res.json();
    }).catch(function () {
      if (window.__SHORTCUTS__) return window.__SHORTCUTS__;
      return null;
    });
  }

  function hostOf(url) {
    try { return new URL(url, location.href).hostname.replace(/^www\./, ''); }
    catch (e) { return String(url || ''); }
  }

  function renderShortcuts(data) {
    var box = document.getElementById('shortcuts-groups');
    var groups = data && data.groups;
    if (!groups || !groups.length) {
      box.innerHTML = '<p class="shortcuts-empty">没有可用的快捷方式配置。</p>';
      return;
    }
    box.innerHTML = groups.map(function (group) {
      var items = group.items || [];
      return '<section class="shortcut-group"><div class="shortcut-group-head"><h2>' + esc(group.name || '未分组') +
        '</h2><span class="shortcut-count">' + items.length + '</span></div><div class="shortcut-grid">' +
        items.map(function (item) {
          var icon = item.icon || (item.name || '?').slice(0, 1);
          var mark = /^https?:\/\//i.test(icon)
            ? '<img src="' + esc(icon) + '" alt="">'
            : esc(icon);
          var color = item.color || '#7c9cff';
          return '<a class="shortcut-card" href="' + esc(item.url || '#') + '" target="_blank" rel="noopener noreferrer"' +
            ' style="--mark-color:' + esc(color) + '">' +
            '<span class="shortcut-mark" aria-hidden="true">' + mark + '</span>' +
            '<span class="shortcut-body"><span class="shortcut-name">' + esc(item.name || item.url || '') + '</span>' +
            '<span class="shortcut-desc">' + esc(item.description || '') + '</span>' +
            '<span class="shortcut-url">' + esc(hostOf(item.url || '')) + '</span></span></a>';
        }).join('') + '</div></section>';
    }).join('');
  }

  /* ---------------- 导出 ---------------- */

  function downloadBlob(filename, content, mime) {
    var blob = new Blob([content], { type: mime || 'text/plain;charset=utf-8' });
    var url = URL.createObjectURL(blob);
    var a = document.createElement('a');
    a.href = url;
    a.download = filename;
    document.body.appendChild(a);
    a.click();
    a.remove();
    setTimeout(function () { URL.revokeObjectURL(url); }, 1000);
  }

  function csvEscape(value) {
    var s = value == null ? '' : String(value);
    if (/[",\r\n]/.test(s)) return '"' + s.replace(/"/g, '""') + '"';
    return s;
  }

  function buildCsv(logs, onlyFailures) {
    var header = ['日期', '实例', '开始时间(本地)', '结束时间(本地)', '状态', '耗时(秒)', '失败应用数量', '失败应用', '失败分类', '已自动补跑', '未执行应用'];
    var lines = [header.map(csvEscape).join(',')];
    logs.forEach(function (day) {
      (day.runs || []).forEach(function (run) {
        if (onlyFailures && run.status === 'success') return;
        var types = getFailureTypes(run).map(function (t) { return FAILURE_LABELS[t] || t; });
        var endIso = runEndIso(run);
        lines.push([
          day.date, run.name, fmtDateTime(run.start), endIso ? fmtDateTime(endIso) : '',
          statusLabel(run.status), run.durSec == null ? '' : run.durSec,
          (run.failedApps || []).length, (run.failedApps || []).join('、'),
          types.join(' / '), isRunRetried(day, run) ? '是' : '否', run.noApps ? '是' : '否'
        ].map(csvEscape).join(','));
      });
    });
    return '\ufeff' + lines.join('\r\n') + '\r\n';
  }

  function latestSummaryText() {
    var logs = sortLogs(allLogs());
    if (!logs.length) return '暂无运行记录';
    var day = logs[0];
    var accts = day.accounts || [];
    var parts = accts.map(function (a) { return accountName(a) + (a.ok === true ? ' 成功' : ' 失败'); });
    var total = dayTotals(day);
    var failed = [];
    accts.forEach(function (a) { (a.failedApps || []).forEach(function (x) { if (failed.indexOf(x) < 0) failed.push(x); }); });
    var lines = [
      '最近一次运行：' + fmtFullDateCN(day.date) + '（' + fmtWeekday(day.date) + '）',
      parts.join(' · '),
      '成功 ' + (Number(day.success) || 0) + ' · 失败 ' + (Number(day.fail) || 0) +
        (total != null ? ' · 总耗时 ' + fmtDurShort(total) : ''),
      failed.length ? '失败应用：' + failed.join('、') : '无失败应用',
      '数据更新：' + (validDate(state.data && state.data.updatedAt) ? fmtDateTime(state.data.updatedAt) : '—')
    ];
    return lines.join('\n');
  }

  function copyText(text) {
    if (navigator.clipboard && navigator.clipboard.writeText) {
      return navigator.clipboard.writeText(text);
    }
    return new Promise(function (resolve, reject) {
      try {
        var ta = document.createElement('textarea');
        ta.value = text;
        ta.style.position = 'fixed';
        ta.style.opacity = '0';
        document.body.appendChild(ta);
        ta.select();
        document.execCommand('copy');
        ta.remove();
        resolve();
      } catch (e) { reject(e); }
    });
  }

  var toastTimer = null;
  function toast(message) {
    var el = document.getElementById('toast');
    el.textContent = message;
    el.hidden = false;
    if (toastTimer) clearTimeout(toastTimer);
    toastTimer = setTimeout(function () { el.hidden = true; }, 2600);
  }

  /* ---------------- 数据加载 ---------------- */

  function loadViaScript() {
    return new Promise(function (resolve, reject) {
      var script = document.createElement('script');
      script.src = 'daily-log.js?t=' + Date.now();
      script.onload = function () {
        if (window.__DAILY_LOG__) resolve(window.__DAILY_LOG__);
        else reject(new Error('daily-log.js 未提供数据'));
      };
      script.onerror = function () { reject(new Error('无法加载 daily-log.js')); };
      document.head.appendChild(script);
    });
  }

  async function loadData() {
    try {
      var res = await fetch('daily-log.json?t=' + Date.now(), { cache: 'no-store' });
      if (!res.ok) throw new Error('HTTP ' + res.status);
      return await res.json();
    } catch (e) {
      // 本地直接双击打开时 fetch 会被浏览器拦截，退回读取与 JSON 同源的脚本文件
      return await loadViaScript();
    }
  }

  function showLoadError(message) {
    var box = document.getElementById('load-error');
    box.hidden = false;
    document.getElementById('load-error-text').textContent = message || '未知错误';
    document.getElementById('stats').hidden = true;
    document.getElementById('chart-card').hidden = true;
    document.getElementById('trend-section').hidden = true;
    document.getElementById('latest-card').hidden = true;
    document.getElementById('export-panel').hidden = true;
    document.getElementById('daily-list').innerHTML = '';
    document.getElementById('daily-empty').hidden = true;
    document.getElementById('filter-summary').textContent = '';
    document.getElementById('health-title').textContent = '数据加载失败';
    document.getElementById('health-summary').textContent = '请检查网络或数据文件';
    document.getElementById('health-dot').className = 'health-dot bad';
  }

  function hideLoadError() {
    document.getElementById('load-error').hidden = true;
  }

  async function refreshData(manual) {
    if (state.loading) return;
    state.loading = true;
    updateRefreshButton();
    try {
      var data = await loadData();
      if (!data || !Array.isArray(data.logs)) throw new Error('数据格式无效');
      state.data = data;
      state.error = null;
      state.lastRefreshAt = new Date();
      hideLoadError();
      renderAll();
      if (manual) toast('数据已刷新');
    } catch (e) {
      state.error = e;
      showLoadError(e && e.message ? e.message : String(e));
      if (manual) toast('刷新失败：' + (e && e.message ? e.message : '未知错误'));
    } finally {
      state.loading = false;
      updateRefreshButton();
    }
  }

  /* ---------------- 总渲染 ---------------- */

  function renderAll() {
    if (!state.data) return;
    var data = state.data;
    var logs = sortLogs(data.logs || []);
    document.getElementById('footer-updated').textContent =
      validDate(data.updatedAt) ? ('数据更新于 ' + fmtUpdated(data.updatedAt)) : '';
    document.getElementById('export-panel').hidden = !logs.length;

    renderHealth(data);
    renderLatest(data);
    populateInstanceFilter();
    syncFilterUI();

    var filtered = getFilteredLogs();
    renderFilterSummary(filtered);

    if (!logs.length) {
      document.getElementById('stats').hidden = true;
      document.getElementById('chart-card').hidden = true;
      document.getElementById('trend-section').hidden = true;
      renderList([]);
      return;
    }

    if (!filtered.length) {
      document.getElementById('stats').hidden = true;
      document.getElementById('chart-card').hidden = true;
      document.getElementById('trend-section').hidden = true;
      renderList([]);
      return;
    }

    renderStats(filtered);
    renderChart(filtered);
    renderTrends(filtered);
    renderList(filtered);
  }

  /* ---------------- 交互 ---------------- */

  function switchView(name) {
    var valid = ['daily', 'shortcuts', 'about'];
    if (valid.indexOf(name) < 0) name = 'daily';
    document.querySelectorAll('.tab').forEach(function (btn) {
      btn.classList.toggle('active', btn.dataset.view === name);
    });
    document.querySelectorAll('.view').forEach(function (view) {
      view.classList.toggle('active', view.id === 'view-' + name);
    });
    if (history.replaceState) history.replaceState(null, '', name === 'daily' ? './' : '#' + name);
    window.scrollTo({ top: 0, behavior: 'auto' });
  }

  function bindEvents() {
    document.querySelectorAll('.tab').forEach(function (btn) {
      btn.addEventListener('click', function () { switchView(btn.dataset.view); });
    });

    document.getElementById('refresh-btn').addEventListener('click', function () { refreshData(true); });
    document.getElementById('retry-btn').addEventListener('click', function () { refreshData(true); });

    document.getElementById('range-filters').addEventListener('click', function (e) {
      var btn = e.target.closest('button[data-range]');
      if (!btn) return;
      state.range = btn.dataset.range;
      state.from = '';
      state.to = '';
      renderAll();
    });

    document.getElementById('instance-filter').addEventListener('change', function (e) {
      state.instance = e.target.value;
      renderAll();
    });

    document.getElementById('fail-only').addEventListener('change', function (e) {
      state.failOnly = !!e.target.checked;
      renderAll();
    });

    function onDateChange() {
      state.from = document.getElementById('date-from').value;
      state.to = document.getElementById('date-to').value;
      state.range = (state.from || state.to) ? 'custom' : 'all';
      renderAll();
    }
    document.getElementById('date-from').addEventListener('change', onDateChange);
    document.getElementById('date-to').addEventListener('change', onDateChange);

    document.getElementById('clear-filters').addEventListener('click', function () {
      state.range = 'all';
      state.instance = 'all';
      state.failOnly = false;
      state.from = '';
      state.to = '';
      renderAll();
    });

    document.getElementById('daily-list').addEventListener('click', function (e) {
      var btn = e.target.closest('[data-detail-day]');
      if (!btn) return;
      showDetail(btn.getAttribute('data-detail-day'), btn.getAttribute('data-detail-name'), btn.getAttribute('data-detail-start'));
    });

    document.getElementById('export-json').addEventListener('click', function () {
      if (!state.data) { toast('还没有数据'); return; }
      downloadBlob('daily-log-' + localDateStr(new Date()) + '.json', JSON.stringify(state.data, null, 2), 'application/json;charset=utf-8');
      toast('已下载当前数据 JSON');
    });

    document.getElementById('export-csv').addEventListener('click', function () {
      var logs = getFilteredLogs();
      downloadBlob('daily-log-' + localDateStr(new Date()) + '.csv', buildCsv(logs, false), 'text/csv;charset=utf-8');
      toast('已下载 CSV（按当前筛选）');
    });

    document.getElementById('export-failures').addEventListener('click', function () {
      var logs = getFilteredLogs();
      downloadBlob('daily-log-failures-' + localDateStr(new Date()) + '.csv', buildCsv(logs, true), 'text/csv;charset=utf-8');
      toast('已下载失败记录（按当前筛选）');
    });

    document.getElementById('copy-summary').addEventListener('click', function () {
      var text = latestSummaryText();
      copyText(text).then(function () { toast('已复制最近一次运行摘要'); })
        .catch(function () {
          showSummaryDialog(text);
          toast('复制失败，已显示摘要文本');
        });
    });

    var dialog = document.getElementById('detail-dialog');
    document.getElementById('detail-close').addEventListener('click', function () { dialog.close(); });
    dialog.addEventListener('click', function (e) {
      if (e.target === dialog) dialog.close();
    });
  }

  function registerServiceWorker() {
    if (!('serviceWorker' in navigator)) return;
    if (!(location.protocol === 'https:' || location.hostname === 'localhost' || location.hostname === '127.0.0.1')) return;
    window.addEventListener('load', function () {
      navigator.serviceWorker.register('./sw.js').catch(function () {});
    });
  }

  async function init() {
    document.getElementById('year').textContent = String(new Date().getFullYear());
    bindEvents();
    registerServiceWorker();
    loadShortcuts().then(function (data) { state.shortcuts = data; renderShortcuts(data); }).catch(function () {});
    var initialView = location.hash.slice(1);
    if (initialView) switchView(initialView);
    await refreshData(false);
  }

  init();
})();
