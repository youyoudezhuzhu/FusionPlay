'use strict';

// Single-speaker output settings. The draft stays local until Save; the server
// compares the original audio configuration under its write lock before
// changing hardware. Exactly one device may be enabled at a time.
FP.editOutputs = async function (original, fail, changed) {
  const $ = id => document.getElementById(id);
  const clone = value => JSON.parse(JSON.stringify(value));
  const draft = clone(original);
  const select = $('output-select');
  const save = $('outputs-save');
  let discovered = (await FP.api.devices()).devices;
  let busy = false;

  function edited() {
    const dirty = JSON.stringify(draft) !== JSON.stringify(original);
    changed(dirty);
    save.disabled = busy || !dirty;
  }
  function selected() { return draft.devices.find(device => device.id === select.value); }
  function available() {
    return new Map([...discovered, ...draft.devices].map(device => [device.id, device]));
  }
  function bindOnly(device) {
    for (const item of draft.devices) item.enabled = item === device;
  }
  function selectOutput() {
    const device = selected();
    const info = discovered.find(item => item.id === select.value);
    $('output-fields').disabled = !select.options.length;
    $('output-owner').textContent = !info ? '当前离线' :
      device?.enabled ? '当前输出音箱' : '未启用';
    $('output-enable').checked = Boolean(device?.enabled);
    $('output-forget').disabled = !device;
    $('output-test').disabled = !original.devices.some(item => item.id === select.value);
    $('output-gain').value = device?.gain_db ?? 0;
    $('output-delay').value = device?.delay_ms ?? 0;
    const rate = device?.sample_rate || 0;
    const rates = [...new Set([0, rate, ...(info?.sample_rates || [])])].sort((a,b) => a-b);
    $('output-rate').replaceChildren(...rates.map(hz => new Option(hz ? hz + ' Hz' : '设备默认', hz)));
    $('output-rate').value = rate;
  }
  function listOutputs() {
    // Open on the bound speaker, then keep whatever the user picked.
    const id = select.value || draft.devices.find(device => device.enabled)?.id || '';
    const all = available();
    select.replaceChildren(...Array.from(all.values(), d => new Option(d.name || d.id, d.id)));
    if (all.has(id)) select.value = id;
    selectOutput();
  }
  function changeDevice(field, value) {
    let device = selected();
    if (!device) {
      const info = available().get(select.value);
      if (!info) return;
      device = {id:info.id, name:info.name || info.id, enabled:false, gain_db:0, delay_ms:0, sample_rate:0};
      draft.devices.push(device);
    }
    if (field === 'enabled') {
      device.enabled = value;
      if (value) bindOnly(device);
    } else {
      device[field] = value;
    }
    edited();
  }
  // Choosing a speaker in the list is the bind action; Save applies it.
  select.onchange = () => {
    if (select.value) changeDevice('enabled', true);
    selectOutput();
  };
  $('output-enable').onchange = event => { changeDevice('enabled', event.target.checked); selectOutput(); };
  for (const [id, field] of [['output-gain','gain_db'], ['output-delay','delay_ms'], ['output-rate','sample_rate']]) {
    $(id).onchange = event => {
      if (!event.target.value || !event.target.reportValidity()) { selectOutput(); return; }
      changeDevice(field, Number(event.target.value));
    };
  }
  $('output-level').value = draft.global_attenuation_percent;
  $('output-level').oninput = event => {
    if (event.target.validity.valid) { draft.global_attenuation_percent = event.target.valueAsNumber; edited(); }
  };
  $('output-mute').checked = draft.muted;
  $('output-mute').onchange = event => { draft.muted = event.target.checked; edited(); };
  $('output-refresh').onclick = async () => {
    try {
      await FP.api.refreshDevices();
      discovered = (await FP.api.devices()).devices;
      listOutputs();
    } catch (error) { fail(error); }
  };
  $('output-test').onclick = async () => {
    try { await FP.api.testTone(select.value); $('notice').textContent = '已发送测试音'; }
    catch (error) { fail(error); }
  };
  $('output-forget').onclick = async () => {
    const id = select.value;
    if (!await FP.confirmAction('保存后移除此音箱的校准及输出配置？','移除配置')) return;
    draft.devices = draft.devices.filter(d => d.id !== id);
    listOutputs(); edited();
  };
  $('outputs-form').onsubmit = async event => {
    event.preventDefault();
    if (busy || save.disabled) return;
    busy = true;
    const form = $('outputs-form');
    form.inert = true; save.disabled = true;
    try {
      await FP.api.saveOutputs(original, draft);
      original = clone(draft);
      changed(false);
      location.reload();
    } catch (error) { fail(error); }
    finally { form.inert = false; busy = false; edited(); }
  };
  listOutputs();
};
