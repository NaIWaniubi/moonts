import { createRuntime } from "./runtime.mjs";

const $ = (selector) => document.querySelector(selector);
const module = await WebAssembly.compile(await (await fetch("./main.wasm")).arrayBuffer());
const runtime = createRuntime(module);
const canvas = $("#chart");
const ctx = canvas.getContext("2d");

const ui = {
  points: $("#points"),
  metric: $("#metric"),
  startMs: $("#start-ms"),
  stepMs: $("#step-ms"),
  baseValue: $("#base-value"),
  amplitude: $("#amplitude"),
  seed: $("#seed"),
  queryRuns: $("#query-runs"),
  promql: $("#promql"),
  evalMs: $("#eval-ms"),
  status: $("#status-text"),
  statusDot: $("#status-dot"),
  coreStatus: $("#core-status"),
  evidence: $("#evidence-output"),
};

let state = null;
let writeResult = null;
let queryResult = null;
let faultResult = null;
let recoveryResult = null;
let afterQueryResult = null;
let lastEvidence = null;
let busy = false;

const numberFormat = new Intl.NumberFormat("zh-CN");

function setStatus(message, tone = "idle") {
  ui.status.textContent = message;
  ui.status.parentElement.dataset.tone = tone;
  ui.coreStatus.className = `core-status ${tone === "error" ? "error" : "online"}`;
  ui.coreStatus.innerHTML = `<i></i> ${tone === "error" ? "WASM 核心异常" : "WASM 核心在线"}`;
}

function setBusy(value) {
  busy = value;
  document.body.classList.toggle("is-busy", value);
  for (const button of document.querySelectorAll("button")) button.disabled = value;
}

function setWorkflow(step) {
  for (const element of document.querySelectorAll(".workflow-step")) {
    const value = Number(element.dataset.step);
    element.classList.toggle("active", value === step);
    element.classList.toggle("complete", value < step);
  }
}

function runV2(...args) {
  const result = runtime.run(["moonts-web-v2", ...args.map(String)]);
  if (result.exitCode !== null && result.exitCode !== 0) {
    throw new Error(`WASM 退出码 ${result.exitCode}：${result.stderr}`);
  }
  const parsed = JSON.parse(result.stdout);
  if (parsed.error) throw new Error(parsed.error);
  return parsed;
}

function requireState() {
  if (!state) throw new Error("请先写入样本，再执行查询、故障注入或恢复。");
  return state;
}

function readNumber(input, fallback = 0) {
  const value = Number(input.value);
  return Number.isFinite(value) ? value : fallback;
}

function currentEvalMs() {
  return readNumber(ui.evalMs, 0);
}

function writeSamples() {
  const points = Math.max(1, Math.min(10000, Math.round(readNumber(ui.points, 180))));
  const start = Math.round(readNumber(ui.startMs, 0));
  const step = Math.max(1, Math.round(readNumber(ui.stepMs, 1000)));
  ui.points.value = String(points);
  ui.evalMs.value = String(start + (points - 1) * step);
  const result = runV2(
    "write",
    points,
    ui.metric.value || "requests",
    start,
    step,
    readNumber(ui.baseValue, 50),
    readNumber(ui.amplitude, 10),
    Math.round(readNumber(ui.seed, 7)),
  );
  state = result.state;
  writeResult = result;
  queryResult = null;
  faultResult = null;
  recoveryResult = null;
  afterQueryResult = null;
  lastEvidence = result;
  setWorkflow(1);
  setStatus(`已写入 ${numberFormat.format(points)} 个样本，生成 ${result.wal.frame_count} 个 WAL 帧。`, "success");
  renderAll();
  return result;
}

function executeQuery() {
  requireState();
  const result = runV2(
    "query",
    state.snapshot_hex,
    state.wal_hex,
    ui.promql.value || "rate(requests[5s])",
    currentEvalMs(),
    Math.max(1, Math.min(100, Math.round(readNumber(ui.queryRuns, 5)))),
  );
  queryResult = result;
  lastEvidence = result;
  if (!recoveryResult) setWorkflow(2);
  setStatus(`PromQL 返回 ${result.query.result_points} 个结果点，p95 ${formatMs(result.query.p95_ms)}。`, "success");
  renderAll();
  return result;
}

function injectFault(mode) {
  requireState();
  const result = runV2("fault", state.snapshot_hex, state.wal_hex, mode);
  state = result.state;
  faultResult = result;
  recoveryResult = null;
  afterQueryResult = null;
  lastEvidence = result;
  setWorkflow(3);
  const label = mode === "torn" ? "WAL 尾帧已撕裂" : "WAL 末帧载荷已翻转";
  setStatus(`${label}，核心检测到：${result.fault.stopped_reason || "无"}。`, "working");
  renderAll();
  return result;
}

function recoverAndCompare() {
  requireState();
  const result = runV2("recover", state.snapshot_hex, state.wal_hex);
  state = result.state;
  recoveryResult = result;
  lastEvidence = result;
  setWorkflow(4);
  renderAll();
  const after = runV2(
    "query",
    state.snapshot_hex,
    state.wal_hex,
    ui.promql.value || "rate(requests[5s])",
    currentEvalMs(),
    Math.max(1, Math.min(100, Math.round(readNumber(ui.queryRuns, 5)))),
  );
  afterQueryResult = after;
  lastEvidence = after;
  setWorkflow(5);
  const reason = result.stopped_reason || "无停止原因";
  setStatus(`恢复完成：${numberFormat.format(result.after.sample_count)} 点，${reason}。`, "success");
  renderAll();
  return result;
}

function resetLab() {
  state = null;
  writeResult = null;
  queryResult = null;
  faultResult = null;
  recoveryResult = null;
  afterQueryResult = null;
  lastEvidence = null;
  setWorkflow(1);
  setStatus("实验已重置。选择预设或写入一份新样本。", "idle");
  renderAll();
}

function formatMs(value) {
  if (!Number.isFinite(value)) return "—";
  return `${value < 1 ? value.toFixed(3) : value.toFixed(2)} ms`;
}

function formatReason(value) {
  return value || "无";
}

function allSamples(result) {
  if (!result?.series) return [];
  return result.series.flatMap((series) => series.samples || []);
}

function activeMetrics() {
  return recoveryResult?.after || faultResult?.metrics || queryResult?.metrics || writeResult?.metrics || null;
}

function activeWal() {
  return recoveryResult?.input_wal || faultResult?.wal || queryResult?.wal || writeResult?.wal || null;
}

function renderMetrics() {
  const metrics = activeMetrics();
  $("#kpi-samples").textContent = metrics ? numberFormat.format(metrics.sample_count) : "—";
  $("#kpi-chunks").textContent = metrics ? numberFormat.format(metrics.chunk_count) : "—";
  $("#kpi-ratio").textContent = metrics ? `${metrics.compression_ratio.toFixed(2)}×` : "—";
  $("#kpi-p95").textContent = queryResult ? formatMs(queryResult.query.p95_ms) : "—";
  $("#kpi-stop").textContent = formatReason(recoveryResult?.stopped_reason || faultResult?.fault?.stopped_reason);
  const wal = activeWal();
  $("#kpi-frames").textContent = wal ? numberFormat.format(wal.frame_count) : "—";

  $("#kpi-samples-note").textContent = recoveryResult
    ? `故障前 ${numberFormat.format(recoveryResult.before.sample_count)} · 丢失 ${recoveryResult.lost_samples}`
    : metrics
      ? "MoonBit 核心实时统计"
      : "等待写入";
  $("#kpi-chunks-note").textContent = metrics ? `${numberFormat.format(metrics.raw_bytes)} → ${numberFormat.format(metrics.encoded_bytes)} 字节` : "等待写入";
  $("#kpi-ratio-note").textContent = metrics ? `节省 ${metrics.saved_percent.toFixed(1)}% 空间` : "原始 / 编码字节";
  $("#kpi-p95-note").textContent = queryResult ? `${queryResult.query.runs} 次真实查询` : "WASM 核心计时";
  $("#kpi-stop-note").textContent = recoveryResult ? "恢复扫描最终状态" : faultResult ? "故障注入已识别" : "尚未执行恢复";
  $("#kpi-frames-note").textContent = wal ? `有效 ${wal.valid_frames} / 拒绝 ${wal.rejected_frames}` : "有效 / 拒绝";
}

function renderChunks() {
  const container = $("#chunk-list");
  container.replaceChildren();
  const chunks = recoveryResult?.chunks || faultResult?.chunks || queryResult?.chunks || writeResult?.chunks || [];
  if (!chunks.length) {
    const empty = document.createElement("p");
    empty.className = "empty-state";
    empty.textContent = "写入样本后显示每个 chunk 的原始字节、编码字节与压缩率。";
    container.append(empty);
    return;
  }
  for (const chunk of chunks) {
    const item = document.createElement("article");
    item.className = "chunk-item";
    const saved = chunk.raw_bytes === 0 ? 0 : (1 - chunk.encoded_bytes / chunk.raw_bytes) * 100;
    item.innerHTML = `
      <div class="chunk-item-head">
        <span>Chunk ${String(chunk.index + 1).padStart(2, "0")} · ${numberFormat.format(chunk.samples)} 点</span>
        <strong>${chunk.compression_ratio.toFixed(2)}×</strong>
      </div>
      <div class="chunk-bar"><span style="width:${Math.max(4, Math.min(100, saved))}%"></span></div>
      <div class="chunk-item-meta">
        <span>${chunk.start_ms} → ${chunk.end_ms} ms</span>
        <span>${numberFormat.format(chunk.raw_bytes)} → ${numberFormat.format(chunk.encoded_bytes)} B</span>
      </div>`;
    container.append(item);
  }
}

function renderWal() {
  const container = $("#wal-grid");
  container.replaceChildren();
  const wal = activeWal();
  $("#wal-summary").textContent = wal ? `${numberFormat.format(wal.bytes)} 字节` : "0 字节";
  if (!wal || !wal.frames.length) {
    const empty = document.createElement("p");
    empty.className = "empty-state";
    empty.textContent = wal?.bytes === 0 ? "恢复检查点已截断 WAL。" : "每个方块代表一个真实 WAL 帧；颜色表示 CRC 校验结果。";
    container.append(empty);
    return;
  }
  const visible = wal.frames.slice(0, 240);
  for (const frame of visible) {
    const cell = document.createElement("span");
    cell.className = `wal-frame ${frame.status}`;
    cell.title = `帧 ${frame.index + 1} · 偏移 ${frame.offset} · ${frame.payload_bytes} 字节载荷 · ${frame.status}`;
    container.append(cell);
  }
  if (wal.frames.length > visible.length) {
    const more = document.createElement("p");
    more.className = "empty-state";
    more.textContent = `仅显示前 ${visible.length} 帧，共 ${numberFormat.format(wal.frames.length)} 帧。`;
    container.append(more);
  }
}

function renderTimeline() {
  const container = $("#timeline");
  container.replaceChildren();
  const timeline = recoveryResult?.recovery?.timeline || [];
  $("#recovery-badge").textContent = recoveryResult ? (recoveryResult.stopped_reason ? "安全恢复" : "完整恢复") : "未开始";
  if (!timeline.length) {
    const empty = document.createElement("li");
    empty.className = "empty-state";
    empty.textContent = "执行“重启恢复”后，这里展示扫描、校验、重放与检查点步骤。";
    container.append(empty);
    return;
  }
  for (const entry of timeline) {
    const item = document.createElement("li");
    item.dataset.phase = entry.phase;
    const title = document.createElement("strong");
    title.textContent = entry.title;
    const detail = document.createElement("small");
    detail.textContent = entry.detail;
    item.append(title, detail);
    container.append(item);
  }
}

function setCompareRow(rowIndex, values) {
  const row = $("#compare-body").rows[rowIndex];
  for (let i = 0; i < values.length; i++) row.cells[i + 1].textContent = values[i];
}

function renderCompare() {
  const before = recoveryResult?.before || writeResult?.metrics || queryResult?.metrics;
  const after = recoveryResult?.after || (recoveryResult ? null : activeMetrics());
  const beforeQueryPoints = queryResult?.query?.result_points;
  const afterQueryPoints = afterQueryResult?.query?.result_points;
  const beforeChunks = before?.chunk_count;
  const afterChunks = after?.chunk_count;
  const beforeP95 = queryResult?.query?.p95_ms;
  const afterP95 = afterQueryResult?.query?.p95_ms;
  const faultReason = faultResult?.fault?.stopped_reason;
  const recoveryReason = recoveryResult?.stopped_reason;

  setCompareRow(0, [
    before ? numberFormat.format(before.sample_count) : "—",
    after ? numberFormat.format(after.sample_count) : "—",
    before && after ? `${after.sample_count - before.sample_count >= 0 ? "+" : ""}${after.sample_count - before.sample_count}` : "—",
  ]);
  setCompareRow(1, [
    beforeQueryPoints === undefined ? "—" : numberFormat.format(beforeQueryPoints),
    afterQueryPoints === undefined ? "—" : numberFormat.format(afterQueryPoints),
    beforeQueryPoints !== undefined && afterQueryPoints !== undefined ? `${afterQueryPoints - beforeQueryPoints >= 0 ? "+" : ""}${afterQueryPoints - beforeQueryPoints}` : "—",
  ]);
  setCompareRow(2, [
    beforeChunks === undefined ? "—" : numberFormat.format(beforeChunks),
    afterChunks === undefined ? "—" : numberFormat.format(afterChunks),
    beforeChunks !== undefined && afterChunks !== undefined ? `${afterChunks - beforeChunks >= 0 ? "+" : ""}${afterChunks - beforeChunks}` : "—",
  ]);
  setCompareRow(3, [
    beforeP95 === undefined ? "—" : formatMs(beforeP95),
    afterP95 === undefined ? "—" : formatMs(afterP95),
    beforeP95 !== undefined && afterP95 !== undefined ? `${afterP95 - beforeP95 >= 0 ? "+" : ""}${(afterP95 - beforeP95).toFixed(3)} ms` : "—",
  ]);
  setCompareRow(4, [
    faultReason ? formatReason(faultReason) : "无",
    recoveryResult ? formatReason(recoveryReason) : "—",
    recoveryResult ? (faultReason === recoveryReason ? "一致" : "变化") : "—",
  ]);
}

function renderEvidence() {
  ui.evidence.textContent = lastEvidence ? JSON.stringify(lastEvidence, null, 2) : "尚无实验数据。";
}

function drawChart(samples, queryPoints) {
  const width = canvas.width;
  const height = canvas.height;
  ctx.clearRect(0, 0, width, height);
  ctx.fillStyle = "#060b14";
  ctx.fillRect(0, 0, width, height);

  const pad = { left: 66, right: 28, top: 30, bottom: 42 };
  const plotWidth = width - pad.left - pad.right;
  const plotHeight = height - pad.top - pad.bottom;
  ctx.strokeStyle = "rgba(148, 163, 184, 0.10)";
  ctx.lineWidth = 1;
  ctx.font = '12px "Segoe UI", "Microsoft YaHei", sans-serif';
  ctx.fillStyle = "#71829f";
  for (let i = 0; i <= 4; i++) {
    const y = pad.top + (plotHeight * i) / 4;
    ctx.beginPath();
    ctx.moveTo(pad.left, y);
    ctx.lineTo(width - pad.right, y);
    ctx.stroke();
  }

  if (!samples.length) {
    ctx.fillStyle = "#71829f";
    ctx.font = '16px "Segoe UI", "Microsoft YaHei", sans-serif';
    ctx.textAlign = "center";
    ctx.fillText("等待 MoonBit 核心返回样本", width / 2, height / 2);
    return;
  }

  const values = samples.map((sample) => sample.value);
  let min = Math.min(...values);
  let max = Math.max(...values);
  if (min === max) {
    min -= 1;
    max += 1;
  }
  const margin = (max - min) * 0.12;
  min -= margin;
  max += margin;
  const firstTs = samples[0].timestamp_ms;
  const lastTs = samples[samples.length - 1].timestamp_ms;
  const span = Math.max(1, lastTs - firstTs);
  const xFor = (timestamp) => pad.left + ((timestamp - firstTs) / span) * plotWidth;
  const yFor = (value) => pad.top + (1 - (value - min) / (max - min)) * plotHeight;

  ctx.textAlign = "right";
  for (let i = 0; i <= 4; i++) {
    const value = max - ((max - min) * i) / 4;
    const y = pad.top + (plotHeight * i) / 4;
    ctx.fillText(value.toFixed(1), pad.left - 12, y + 4);
  }
  ctx.textAlign = "center";
  for (let i = 0; i <= 4; i++) {
    const timestamp = Math.round(firstTs + (span * i) / 4);
    const x = pad.left + (plotWidth * i) / 4;
    ctx.fillText(String(timestamp), x, height - 14);
  }

  const gradient = ctx.createLinearGradient(0, pad.top, 0, height - pad.bottom);
  gradient.addColorStop(0, "rgba(99, 230, 255, 0.22)");
  gradient.addColorStop(1, "rgba(99, 230, 255, 0)");
  ctx.beginPath();
  samples.forEach((sample, index) => {
    const x = xFor(sample.timestamp_ms);
    const y = yFor(sample.value);
    if (index === 0) ctx.moveTo(x, y);
    else ctx.lineTo(x, y);
  });
  ctx.lineTo(xFor(samples[samples.length - 1].timestamp_ms), height - pad.bottom);
  ctx.lineTo(xFor(samples[0].timestamp_ms), height - pad.bottom);
  ctx.closePath();
  ctx.fillStyle = gradient;
  ctx.fill();

  ctx.beginPath();
  samples.forEach((sample, index) => {
    const x = xFor(sample.timestamp_ms);
    const y = yFor(sample.value);
    if (index === 0) ctx.moveTo(x, y);
    else ctx.lineTo(x, y);
  });
  ctx.strokeStyle = "#63e6ff";
  ctx.lineWidth = 2.5;
  ctx.shadowColor = "rgba(99, 230, 255, 0.45)";
  ctx.shadowBlur = 12;
  ctx.stroke();
  ctx.shadowBlur = 0;

  for (const point of queryPoints) {
    if (point.timestamp_ms < firstTs || point.timestamp_ms > lastTs) continue;
    const x = xFor(point.timestamp_ms);
    const y = yFor(point.value);
    ctx.beginPath();
    ctx.arc(x, y, 6, 0, Math.PI * 2);
    ctx.fillStyle = "#b8f36b";
    ctx.shadowColor = "rgba(184, 243, 107, 0.8)";
    ctx.shadowBlur = 16;
    ctx.fill();
    ctx.shadowBlur = 0;
    ctx.strokeStyle = "#07100a";
    ctx.lineWidth = 2;
    ctx.stroke();
  }

  $("#chart-range").textContent = `${firstTs} → ${lastTs} ms`;
  $("#chart-count").textContent = `${numberFormat.format(samples.length)} 个样本`;
}

function renderAll() {
  renderMetrics();
  renderChunks();
  renderWal();
  renderTimeline();
  renderCompare();
  renderEvidence();
  const samples = allSamples(recoveryResult) .length
    ? allSamples(recoveryResult)
    : allSamples(faultResult).length
      ? allSamples(faultResult)
      : allSamples(writeResult);
  const queryPoints = allSamples(afterQueryResult).length ? allSamples(afterQueryResult) : allSamples(queryResult);
  drawChart(samples, queryPoints);
}

async function guarded(action) {
  if (busy) return;
  setBusy(true);
  try {
    await action();
  } catch (error) {
    setStatus(error instanceof Error ? error.message : String(error), "error");
  } finally {
    setBusy(false);
  }
}

async function runPreset(name) {
  await guarded(async () => {
    resetLab();
    if (name === "crash") {
      ui.points.value = "240";
    } else {
      ui.points.value = "180";
    }
    writeSamples();
    await new Promise((resolve) => setTimeout(resolve, 160));
    executeQuery();
    if (name === "crash") {
      await new Promise((resolve) => setTimeout(resolve, 160));
      injectFault("torn");
      await new Promise((resolve) => setTimeout(resolve, 160));
      recoverAndCompare();
    } else if (name === "corrupt") {
      await new Promise((resolve) => setTimeout(resolve, 160));
      injectFault("crc");
      await new Promise((resolve) => setTimeout(resolve, 160));
      recoverAndCompare();
    } else {
      setStatus("正常写入实验完成：样本、chunk 压缩与 PromQL 基线均已由核心返回。", "success");
    }
  });
}

$("#write-button").addEventListener("click", () => guarded(() => writeSamples()));
$("#query-button").addEventListener("click", () => guarded(() => executeQuery()));
$("#torn-button").addEventListener("click", () => guarded(() => injectFault("torn")));
$("#crc-button").addEventListener("click", () => guarded(() => injectFault("crc")));
$("#recover-button").addEventListener("click", () => guarded(() => recoverAndCompare()));
$("#reset-button").addEventListener("click", () => guarded(() => resetLab()));
for (const button of document.querySelectorAll("[data-preset]")) {
  button.addEventListener("click", () => runPreset(button.dataset.preset));
}

renderAll();
setStatus("WASM 核心已装载，正在运行正常写入基线。", "working");
await runPreset("normal");
