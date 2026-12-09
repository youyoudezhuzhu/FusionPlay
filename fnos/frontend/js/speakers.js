'use strict';

(async function () {
  const $ = id => document.getElementById(id);
  const api = FP.api;
  let outputDirty = false;
  let curveDirty = false;
  function node(tag, cls, text) {
    const el = document.createElement(tag);
    if (cls) el.className = cls;
    if (text) el.textContent = text;
    return el;
  }
  function fail(error) {
    if (window.fpRecordBrowserError) window.fpRecordBrowserError(error.stack || error.message || error);
    $('notice').textContent = error.message || String(error);
    $('retry').hidden = false;
  }
  $('retry').onclick = () => location.reload();
  window.addEventListener('pageshow', event => {
    if (event.persisted && !outputDirty && !curveDirty) location.reload();
  });
  window.addEventListener('beforeunload', event => {
    if (outputDirty || curveDirty) { event.preventDefault(); event.returnValue = ''; }
  });

  try {
    const config = await api.config();
    const bound = config.audio.devices.find(device => device.enabled) || null;
    $('room-label').textContent = bound ? (bound.name || bound.id) : '尚未选择输出音箱';
    $('curve-label').textContent = bound ? (bound.name || bound.id) : '';
    $('curve-note').textContent = bound ? '曲线只作用于当前输出音箱。' :
      '请先在上方选择一个输出音箱并保存，再调节音量响应。';

    const scene = FP.initGlass();
    let refreshing = false;
    async function refreshMedia() {
      if (refreshing || document.hidden) return;
      refreshing = true;
      try {
        const status = await api.status().catch(() => null);
        scene(status);
        const protocol = status?.current_source;
        const media = protocol && status.media;
        const source = {airplay:'AirPlay',dlna:'DLNA',miplay:'妙播'}[protocol] || protocol;
        $('speaker-hint').textContent = !status ? '接收器暂不可用' : !source ? '等待投送' :
          [source, media?.title].filter(Boolean).join(' · ');
      } finally { refreshing = false; }
    }
    refreshMedia();
    window.setInterval(refreshMedia, 4000);
    document.addEventListener('visibilitychange', refreshMedia);

    await FP.editOutputs(config.audio, fail, changed => { outputDirty = changed; });
    if (bound) editCurve(bound);
  } catch (error) { fail(error); }

  function editCurve(device) {
    let original = device.curve || {kind:'balanced',points:[]};
    let curve = JSON.parse(JSON.stringify(original));
    let saving = false;
    $('editor').hidden = false;
    const chart = FP.createCurveChart($('graph'), { probe: () => Number($('probe').value), onCurveChange(points) {
      curve.points = points; render();
    }});
    function probe() {
      const x = Number($('probe').value);
      const y = FP.curve.outputAt(curve.kind, curve.points, x / 100);
      $('readout').textContent = x + '% → ' + Math.round(y * 100) + '%';
    }
    function render() {
      curveDirty = JSON.stringify(curve) !== JSON.stringify(original);
      $('save-state').textContent = curveDirty ? '尚未保存' : '';
      $('save').disabled = saving || !curveDirty;
      for (const btn of $('modes').children) btn.setAttribute('aria-pressed',btn.value === curve.kind);
      $('custom').hidden = curve.kind !== 'custom';
      chart.setData({...curve, editable:curve.kind === 'custom'});
      if (curve.kind === 'custom') pointRows();
      probe();
    }
    function pointRows() {
      const rows = $('points');
      while (rows.childElementCount > curve.points.length) rows.lastChild.remove();
      curve.points.forEach((point,i) => {
        let row = rows.children[i];
        if (!row) {
          row = node('div','point');
          for (const axis of [0,1]) {
            const field = node('input'); field.type = 'number'; field.step = '1';
            field.setAttribute('aria-label',(i+1)+' 号点'+(axis ? '输出' : '输入')+'百分比');
            field.onchange = () => {
              const v = field.valueAsNumber / 100;
              if (Number.isFinite(v)) {
                const [x,y] = curve.points[i];
                chart.movePoint(i, axis === 0 ? v : x, axis === 1 ? v : y);
              }
              render();
            };
            if (axis) row.append(document.createTextNode('→'));
            row.append(field);
          }
          const del = node('button','','×'); del.setAttribute('aria-label','删除第 '+(i+1)+' 个点');
          del.onclick = () => { curve.points.splice(i,1); render(); };
          row.append(del); rows.append(row);
        }
        row.querySelectorAll('input').forEach((el,axis) => { el.value = Math.round(point[axis]*100); });
      });
    }
    for (const [kind,label] of Object.entries(FP.curve.KIND_LABELS)) {
      const button = node('button','',label); button.value = kind;
      button.onclick = () => {
        if (kind === 'custom' && !curve.points.length) curve.points = FP.curve.neutralPoints();
        curve.kind = kind; render();
      };
      $('modes').append(button);
    }
    $('add').onclick = () => chart.addPoint();
    $('reset').onclick = () => { curve.points = FP.curve.neutralPoints(); render(); };
    $('probe').oninput = () => { probe(); chart.redraw(); };
    $('save').onclick = async () => {
      if (saving) return;
      saving = true;
      const sent = JSON.parse(JSON.stringify(curve));
      $('save').disabled = true;
      try {
        await api.saveCalibration({devices:[{id:device.id, curve:sent}]});
        original = sent;
        $('notice').textContent = ''; $('retry').hidden = true;
        render();
        if (!curveDirty) $('save-state').textContent = '已保存至'+(device.name || device.id);
      } catch (error) { fail(error); }
      finally { saving = false; $('save').disabled = !curveDirty; }
    };
    render();
  }
})();
