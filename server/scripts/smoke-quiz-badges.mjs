// Isolated synthetic account and invalid token: no human device is notified.
import { randomBytes, randomUUID, createHash } from "node:crypto";
import { execFileSync } from "node:child_process";
import assert from "node:assert/strict";
const origin = "https://api.00quiz.com", tenant = randomUUID(), installationId = randomUUID();
const tokens = { app: `qq_app_${randomBytes(32).toString("base64url")}`, mcp: `qq_mcp_${randomBytes(32).toString("base64url")}` };
const now = new Date().toISOString(), expiry = new Date(Date.now() + 15 * 60000).toISOString();
const sql = value => `'${String(value).replaceAll("'", "''")}'`;
function execute(statement) {
  return JSON.parse(execFileSync("npx", ["wrangler", "d1", "execute", "00quiz", "--remote", "--json", "--command", statement], { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] }));
}
async function call(path, kind, body) {
  const response = await fetch(origin + path, { method: "POST", headers: { Authorization: `Bearer ${tokens[kind]}`, "Content-Type": "application/json" }, body: JSON.stringify(body) });
  return { status: response.status, value: await response.json() };
}
async function register(kind, environment, enabled, reminder) {
  const response = await fetch(origin + "/v1/account/quiz-badge-device", { method: "PUT", headers: { Authorization: `Bearer ${tokens[kind]}`, "Content-Type": "application/json" }, body: JSON.stringify({ installationId, deviceToken: "a1".repeat(32), environment, enabled, reminder }) });
  return { status: response.status, value: await response.json() };
}
try {
  execute(`INSERT INTO tenants(id,created_at,updated_at) VALUES (${sql(tenant)},${sql(now)},${sql(now)});` + Object.entries(tokens).map(([kind, token]) => `INSERT INTO credentials(token_hash,id,tenant_id,kind,audience,scopes,label,created_at,expires_at) VALUES (${sql(createHash("sha256").update(token).digest("hex"))},${sql(randomUUID())},${sql(tenant)},${sql(kind)},${sql(origin + (kind === "app" ? "/v1" : "/mcp"))},'quiz:read quiz:write','Synthetic badge smoke',${sql(now)},${sql(expiry)});`).join(""));
  assert.equal(execute(`SELECT COUNT(*) AS n FROM quiz_badge_devices WHERE tenant_id=${sql(tenant)}`)[0].results[0].n, 0);
  assert.equal((await register("mcp", "production", true)).status, 401);
  assert.equal((await register("app", "development", true)).status, 503);
  assert.equal((await register("app", "production", true)).status, 200);
  let removed = false;
  for (let i = 0; i < 8; i++) {
    const count = execute(`SELECT COUNT(*) AS n FROM quiz_badge_devices WHERE tenant_id=${sql(tenant)}`)[0].results[0].n;
    if (!count) { removed = true; break; }
    await new Promise(resolve => setTimeout(resolve, 1500));
  }
  assert.ok(removed, "APNs must prune this invalid device; authentication/transport failures retain it for retry");
  assert.equal((await register("app", "production", false)).status, 200);
  console.log("PASS: opt-in registration, app/MCP isolation, unavailable debug rejection, live production APNs invalid-token cleanup and opt-out.");

  // A retained marker on this invalid token proves the completed reminder was
  // suppressed: attempting delivery instead would make APNs prune the row.
  const time = new Date(), day = time.toISOString().slice(0, 10);
  const reminder = { hour: time.getUTCHours(), minute: time.getUTCMinutes(), timeZone: "UTC" };
  const rpc = (name, args = {}) => call("/mcp", "mcp", { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name, arguments: args } });
  const input = { day, title: "Conditional reminder smoke", hostMessage: "Synthetic fixture only.", questions: Array.from({ length: 5 }, (_, i) => ({ prompt: `Synthetic reminder question ${i}`, topic: "Test", choices: ["A", "B", "C", "D"], correctIndex: 0, explanation: "A is correct." })) };
  const published = await rpc("publish_daily_quiz", input); assert.equal(published.status, 200);
  const packID = published.value.result.structuredContent.id; assert.ok(packID);
  for (let i = 0; i < 5; i++) assert.equal((await call(`/v1/quizzes/${packID}/answers`, "app", { questionIndex: i, choiceIndex: 3 })).status, 200);
  // Seed an already-acknowledged zero badge atomically. Registering this fake
  // token normally would correctly prune it on the initial badge clear before
  // the reminder-specific branch could be exercised.
  execute(`INSERT INTO quiz_badge_devices (tenant_id,installation_id,credential_hash,device_token,environment,enabled,revision,last_badge,updated_at,reminder_hour,reminder_minute,reminder_time_zone,reminder_updated_at)
    VALUES (${sql(tenant)},${sql(installationId)},${sql(createHash("sha256").update(tokens.app).digest("hex"))},${sql("a1".repeat(32))},'production',0,${sql(randomUUID())},0,${sql(now)},${reminder.hour},${reminder.minute},'UTC',${sql(new Date(time.getTime() - 86400000).toISOString())})
    ON CONFLICT(tenant_id,installation_id) DO UPDATE SET last_badge=0,reminder_hour=excluded.reminder_hour,reminder_minute=excluded.reminder_minute,reminder_time_zone='UTC',reminder_updated_at=excluded.reminder_updated_at,last_reminder_day=NULL;`);
  await rpc("get_quiz_context");
  let skipped = false;
  for (let i = 0; i < 8; i++) {
    const rows = execute(`SELECT last_reminder_day FROM quiz_badge_devices WHERE tenant_id=${sql(tenant)}`)[0].results;
    if (rows[0]?.last_reminder_day === day) { skipped = true; break; }
    await new Promise(resolve => setTimeout(resolve, 1000));
  }
  assert.ok(skipped, "A completed quiz must skip the scheduled alert and record the day");
  execute(`DELETE FROM answers WHERE tenant_id=${sql(tenant)} AND pack_id=${sql(packID)} AND question_index=4; UPDATE quiz_badge_devices SET last_reminder_day=NULL WHERE tenant_id=${sql(tenant)};`);
  await rpc("get_quiz_context");
  removed = false;
  for (let i = 0; i < 8; i++) {
    if (!execute(`SELECT COUNT(*) AS n FROM quiz_badge_devices WHERE tenant_id=${sql(tenant)}`)[0].results[0].n) { removed = true; break; }
    await new Promise(resolve => setTimeout(resolve, 1000));
  }
  assert.ok(removed, "Four answers must permit an alert attempt, pruning the invalid token");
  console.log("PASS: live completed quiz suppresses the scheduled reminder; four answers still dispatch to APNs. No human device was notified.");
} finally {
  execute(`DELETE FROM tenants WHERE id=${sql(tenant)}`);
  console.log("Removed the isolated badge smoke account and registrations.");
}
