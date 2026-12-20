/* 每日日常记录：读取 daily-log.json 并渲染。
 * 数据结构：
 * {
 *   updatedAt: "2026-12-04T06:15:00.000Z",
 *   keepDays: 30,
 *   source: "zenless-zone-zero-onedragon",
 *   logs: [{
 *     date: "2026-12-04",
 *     success: 1, fail: 0,
 *     accounts: [{ name: "实例 01", ok: true,
 *                  start: "2026-12-04T06:00:25.000Z", durSec: 927 }]
 *   }]
 * }
 */
(function () {
  'use strict';

  var WEEKDAYS = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];
  var state = { data: null };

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

  function fmtDateCN(dateStr) {
    var d = parseDate(dateStr);
    return (d.getMonth() + 1) + '月' + pad2(d.getDate()) + '日';
  }

  function fmtWeekday(dateStr) {
    return WEEKDAYS[parseDate(dateStr).getDay()];
  }

  function fmtTime(iso) {
    if (!iso) return '';
    var d = new Date(iso);
    if (isNaN(d.getTime())) return '';
    return pad2(d.getHours()) + ':' + pad2(d.getMinutes());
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
    var m = Math.floor(s / 60);
    var rest = s % 60;
    if (m) return m + '分' + pad2(rest) + '秒';
    return rest + '秒';
  }

  function fmtUpdated(iso) {
    if (!iso) return '';
    var d = new Date(iso);
    if (isNaN(d.getTime())) return '';
    return d.getFullYear() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()) +
      ' ' + pad2(d.getHours()) + ':' + pad2(d.getMinutes());
  }

  function accountName(acct) {
    return acct && (acct.name) ? String(acct.name) : '未知实例';
  }

  /* ---------------- 统计 ---------------- */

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
          stats.todayText = '成功' ;
          stats.todayClass = 'ok';
          stats.todaySub = ok + ' 个实例 · ' + fmtDurShort(dayTotals(newest));
        }
        if ((ok || bad) && summary(newest)) stats.todaySub += ' · ' + summary(newest);
      } else if (newest.date === localDateStr(new Date(Date.now() - 86400000))) {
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
      cursor = new Date(cursor.getFullYear(), cursor.getMonth(), cursor.getDate() - 1);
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

  /* ---------------- 渲染 ---------------- */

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

  function renderChart(logs) {
    var recent = logs.slice(0, 14).reverse();
    var card = document.getElementById('chart-card');
    if (recent.length < 2) { card.hidden = true; return; }
    card.hidden = false;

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

  var labels = {success:'成功',fail:'失败',running:'运行中',interrupted:'中断',unknown:'待确认'};
  function summary(day) {
    return ['running','interrupted','unknown'].map(function (s) {
      var n = (day.runs || []).filter(function (r) { return r.status === s; }).length;
      return n ? labels[s] + ' ' + n : '';
    }).filter(Boolean).join(' · ');
  }

  function attempts(day) {
    var runs = day.runs || [];
    if (!runs.length || (runs.length === day.accounts.length && !summary(day))) return '';
    return '<details class="attempts"><summary>运行明细 · ' + runs.length + ' 条</summary>' +
      runs.map(function (r) {
        return '<div><time>' + esc(fmtTime(r.start)) + '</time><span>' + esc(accountName(r)) +
          '</span><b class="' + esc(r.status) + '">' + esc(labels[r.status] || '待确认') + '</b></div>';
      }).join('') + '</details>';
  }

  function renderList(logs) {
    var today = localDateStr(new Date());
    var list = document.getElementById('daily-list');
    var empty = document.getElementById('daily-empty');

    if (!logs.length) {
      list.innerHTML = '';
      empty.hidden = false;
      return;
    }
    empty.hidden = true;

    list.innerHTML = logs.map(function (day) {
      var bad = Number(day.fail) > 0;
      var total = dayTotals(day);
      var cls = 'day-card' + (day.date === today ? ' is-today' : '') + (bad ? ' is-bad' : '');

      var badges = '<span class="badge ok">成功 ' + (Number(day.success) || 0) + '</span>';
      if (bad) badges += '<span class="badge bad">失败 ' + Number(day.fail) + '</span>';

      if (summary(day)) badges += '<span class="badge pending">' + esc(summary(day)) + '</span>';
      var accounts = (day.accounts || []).map(function (a) {
        var ok = a && a.ok !== false;
        var time = fmtTime(a && a.start);
        var dur = fmtDurShort(a && a.durSec);
        var meta = [time ? time + ' 开始' : '', dur].filter(Boolean).join(' · ');
        var failedApps = (a && a.failedApps) || [];
        return '<li class="acct ' + (ok ? 'ok' : 'fail') + '">' +
          '<span class="dot"></span>' +
          '<span>' + esc(accountName(a)) + '</span>' +
          (meta ? '<span class="meta">' + esc(meta) + '</span>' : '') +
          (failedApps.length ? '<span class="fail-apps">失败应用：' + esc(failedApps.join('、')) + '</span>' : '') +
          '</li>';
      }).join('');

      return '<article class="' + cls + '">' +
        '<div class="day-head">' +
          '<span class="day-date">' + esc(fmtDateCN(day.date)) + '</span>' +
          '<span class="day-weekday">' + esc(fmtWeekday(day.date)) + '</span>' +
          badges +
          (total != null ? '<span class="day-total">总耗时 ' + esc(fmtDurShort(total)) + '</span>' : '') +
        '</div>' +
        (accounts ? '<ul class="accounts">' + accounts + '</ul>' : '') +
        attempts(day) + '</article>';
    }).join('');
  }

  function renderAll(data) {
    var logs = (data.logs || []).slice().sort(function (a, b) { return a.date < b.date ? 1 : (a.date > b.date ? -1 : 0); });
    state.data = data;

    var updated = fmtUpdated(data.updatedAt);
    var end = 0;
    logs.forEach(function (day) {
      (day.runs || day.accounts || []).forEach(function (r) {
        if (r.durSec != null && Date.parse(r.start)) end = Math.max(end, Date.parse(r.start) + r.durSec * 1000);
      });
    });
    var keep = Number(data.keepDays) || 30;
    document.getElementById('daily-status').textContent =
      '绝区零一条龙 · 每日自动记录 · 保留最近 ' + keep + ' 天' + (updated ? ' · 数据更新 ' + updated : '') + (end ? ' · 最近结束 ' + fmtUpdated(new Date(end).toISOString()) : '');
    document.getElementById('footer-updated').textContent = updated ? ('数据更新于 ' + updated) : '';

    if (!logs.length) {
      document.getElementById('stats').hidden = true;
      document.getElementById('chart-card').hidden = true;
      document.getElementById('daily-empty').hidden = false;
      return;
    }

    renderStats(logs);
    renderChart(logs.filter(function (d) { return d.accounts.length; }));
    renderList(logs);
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
    var statusEl = document.getElementById('daily-status');
    try {
      var res = await fetch('daily-log.json?t=' + Date.now(), { cache: 'no-store' });
      if (!res.ok) throw new Error('HTTP ' + res.status);
      return await res.json();
    } catch (e) {
      // 本地直接双击打开时 fetch 会被浏览器拦截，退回读取与 JSON 同源的脚本文件
      statusEl.textContent = '正在加载本地数据…';
      return await loadViaScript();
    }
  }

  async function init() {
    try {
      var data = await loadData();
      renderAll(data);
    } catch (e) {
      document.getElementById('daily-status').textContent = '数据加载失败：' + e.message;
      document.getElementById('daily-empty').hidden = false;
      document.getElementById('daily-empty').innerHTML =
        '数据加载失败。<br>确认 <code>daily-log.json</code> 与页面在同一个目录。';
    }
    document.getElementById('year').textContent = String(new Date().getFullYear());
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

  document.querySelectorAll('.tab').forEach(function (btn) {
    btn.addEventListener('click', function () { switchView(btn.dataset.view); });
  });

  var initialView = location.hash.slice(1);
  if (initialView) switchView(initialView);

  init();
})();
