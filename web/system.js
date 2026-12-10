// Ti135 system page: the card's state from psud's /system (daemon/src/system.rs), read every 2 s. The updates on
// this page are update.js's.
'use strict';

(() => {
  const $ = id => document.getElementById(id);
  const escape = text => String(text).replace(/[&<>]/g, c => ({'&': '&amp;', '<': '&lt;', '>': '&gt;'}[c]));
  const megabytes = bytes => `${(bytes / 1048576).toFixed(0)} MB`;

  function duration(seconds) {
    const s = Math.floor(seconds);
    const parts = [[Math.floor(s / 86400), 'd'], [Math.floor(s / 3600) % 24, 'h'], [Math.floor(s / 60) % 60, 'min'],
                   [s % 60, 's']];
    const first = parts.findIndex(p => p[0] > 0);
    return parts.slice(first < 0 ? 3 : first).slice(0, 2).map(p => `${p[0]} ${p[1]}`).join(' ');
  }

  function show(s) {
    const memory = s.memory || {};
    const rows = [
      ['Name', s.hostname],
      ['Supply', s.supply],
      ['FPGA version', s.fpga_version],
      ['PSU daemon', s.psud],
      ['Linux', s.kernel && `${s.kernel} (${s.kernel_build})`],
      ['Clock', s.time && `${new Date(s.time * 1000).toISOString().replace('T', ' ').slice(0, 19)} UTC ` +
                         `(${Math.round(s.time - Date.now() / 1000)} s from this computer's)`],
      ['Running for', s.uptime != null && duration(s.uptime)],
      ['Load', s.load],
      ['Memory', memory.MemTotal && `${megabytes(memory.MemAvailable * 1024)} free of ` +
                                    `${megabytes(memory.MemTotal * 1024)}`],
      ['Data partition', s.storage && `${megabytes(s.storage.free)} free of ${megabytes(s.storage.total)}`],
      ...(s.network || []).map(n => [`Network ${n.name}`,
        `${(n.ipv4 || []).join(', ') || 'no address'} \u00b7 ${n.mac || ''}` +
        `${n.speed > 0 ? ` \u00b7 ${n.speed} Mb/s` : ''} \u00b7 received ${megabytes(n.rx_bytes || 0)}, ` +
        `sent ${megabytes(n.tx_bytes || 0)}`]),
    ];
    $('card').querySelector('tbody').innerHTML = rows.filter(r => r[1])
      .map(r => `<tr><th>${escape(r[0])}</th><td>${escape(r[1])}</td></tr>`).join('');
    $('measurements').querySelector('tbody').innerHTML = (s.measurements || [])
      .map(m => `<tr><td>${escape(m.source)}</td><td class="number">${Number(m.value).toFixed(2)}</td>` +
                `<td>${escape(m.unit)}</td></tr>`).join('');
    // the starts before this one: redrawn only when they change (the page is read while it refreshes)
    const starts = s.earlier_starts || [];
    const key = JSON.stringify(starts.map(e => [e.name, e.messages.length]));
    $('starts').textContent = `this is start ${s.start_count ?? '?'}` +
                              `${starts.length ? '' : ' \u00b7 none kept'}`;
    if ($('start_logs').dataset.key !== key) {
      $('start_logs').dataset.key = key;
      $('start_logs').innerHTML = starts.map((e, i) =>
        `<details${i === 0 && e.panic ? ' open' : ''}><summary>${escape(e.name)}` +
        `${e.panic ? ' \u00b7 ended in a kernel panic' : ''}</summary>` +
        `<pre class="log">${escape(e.messages.join('\n'))}</pre></details>`).join('');
    }
    // the log follows its end unless it has been scrolled up
    const log = $('log');
    const atEnd = log.scrollTop + log.clientHeight >= log.scrollHeight - 4;
    log.textContent = (s.log || []).join('\n');
    if (atEnd) log.scrollTop = log.scrollHeight;
  }

  async function refresh() {
    try {
      const r = await fetch('/system', {cache: 'no-store'});
      show(await r.json());
      $('system_status').textContent = '';
      $('system_status').classList.remove('error');
    } catch (e) {
      $('system_status').textContent = `the card does not answer (${e.message})`;
      $('system_status').classList.add('error');
    }
  }

  // ---------------------------------------------------------------- the control programs (/programs)
  function showPrograms(p) {
    const starts = p.starts ? `, starting at ${p.starts.join(', ')}` : '';
    $('programs').textContent = `running: ${p.source}${p.words ? ` (${p.words} program words${starts})` : ''}` +
                                `${p.message ? ` \u00b7 ${p.message}` : ''}`;
    $('programs').classList.toggle('error', !!p.message);
  }

  async function programs(method, body) {
    $('programs_status').textContent = method === 'GET' ? '' : 'loading\u2026';
    $('programs_status').classList.remove('error');
    try {
      const r = await fetch('/programs', {method, body, cache: 'no-store'});
      const result = await r.json();
      if (method === 'GET') {
        showPrograms(result);
      } else if (result.ok) {
        showPrograms(result.programs);
        $('programs_status').textContent = 'loaded';
      } else {
        $('programs_status').textContent = `not loaded: ${result.message}`;
        $('programs_status').classList.add('error');
        showPrograms(await (await fetch('/programs', {cache: 'no-store'})).json());
      }
    } catch (e) {
      $('programs_status').textContent = `the card does not answer (${e.message})`;
      $('programs_status').classList.add('error');
    }
  }

  $('program_file').onchange = () => { $('load_programs').disabled = !$('program_file').files.length; };
  $('load_programs').onclick = async () => programs('POST', await $('program_file').files[0].text());
  $('built_programs').onclick = () => programs('DELETE');

  // ---------------------------------------------------------------- the kept registers (/tunables)
  const escapeHtml = text => String(text).replace(/[&<>"]/g, c => ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;'}[c]));

  function showTunables(t) {
    const rows = t.tunables.map(x => `<tr title="${escapeHtml(x.help)}">
      <td>${escapeHtml(x.name)}</td><td>${x.register}</td><td>${x.value}</td>
      <td>${x.kept === null ? '\u2013' : x.kept}</td>
      <td><input type="number" id="tunable_${x.name}" min="${x.min}" max="${x.max}" step="1" value="${x.kept === null ? x.value : x.kept}"></td>
      <td><button data-set="${x.name}">Set and keep</button>
          <button data-forget="${x.name}" ${x.kept === null ? 'disabled' : ''}>Forget</button></td>
      <td>${escapeHtml(x.help)}</td></tr>`);
    const unknown = (t.unknown || []).map(x => `<tr><td>${escapeHtml(x.name)}</td><td></td><td></td><td>${x.kept}</td>
      <td></td><td><button data-forget="${escapeHtml(x.name)}">Forget</button></td>
      <td>kept, but not a name of this build: left alone</td></tr>`);
    $('tunables').innerHTML = '<tr><th>Name</th><th>Register</th><th>Now</th><th>Kept</th><th>Value</th><th></th><th></th></tr>' +
      rows.join('') + unknown.join('');
    for (const button of $('tunables').querySelectorAll('button[data-set]')) {
      button.onclick = () => {
        const name = button.dataset.set;
        const value = Number($(`tunable_${name}`).value);
        if (Number.isInteger(value)) tunables({[name]: value});
      };
    }
    for (const button of $('tunables').querySelectorAll('button[data-forget]')) {
      button.onclick = () => tunables({[button.dataset.forget]: null});
    }
  }

  async function tunables(values) {
    $('tunables_status').classList.remove('error');
    try {
      if (values) {
        const r = await (await fetch('/tunables', {method: 'POST', body: JSON.stringify(values), cache: 'no-store'})).json();
        $('tunables_status').textContent = r.ok ? 'kept' : `not set: ${r.message}`;
        $('tunables_status').classList.toggle('error', !r.ok);
      }
      showTunables(await (await fetch('/tunables', {cache: 'no-store'})).json());
    } catch (e) {
      $('tunables_status').textContent = `the card does not answer (${e.message})`;
      $('tunables_status').classList.add('error');
    }
  }

  tunables();
  programs('GET');
  refresh();
  setInterval(refresh, 2000);
})();
