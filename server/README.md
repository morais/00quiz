# 00Quiz Worker

TypeScript Worker + D1, based on 00Todo's Apple/OAuth implementation. Install with `npm ci`; run `npm run typecheck` and `npm test`. Tests use SQLite with foreign keys and all real migrations, plus focused Apple and OAuth tests.

Copy `wrangler.toml.sample` to ignored `wrangler.toml`. Set your public origin, native App ID, web Services ID, Apple team/key identifiers, route and D1 database. Enable Sign in with Apple on the native App ID; associate the Services ID and private key with it. Register `https://<api-host>/auth/apple/callback` for web sign-in. Create D1 with `npx wrangler d1 create <name>` and apply `npx wrangler d1 migrations apply <name> --remote`.

Streaks come from a per-account summary in `tenant_streaks`, so a snapshot reads one row instead of the whole history. Apply `0003_streak_summary.sql` before deploying a server that reads it. Each account's summary is built from its history on its first snapshot, then advanced when a quiz's fifth answer lands. Code that adds or removes answers any other way calls `refreshStreak`. `0004_drop_redundant_indexes.sql` drops two indexes no query uses any more, and can be applied before or after deploying.

Install `APPLE_PRIVATE_KEY` and a random 32+ character `OAUTH_SIGNING_SECRET` with Wrangler secrets. An App Store Connect API key is separate from the Sign in with Apple key. Verify `npx wrangler whoami` before deploying with `npm run deploy`. Optional `MCP_VERIFIED_CLIENTS` maps exact client callback URLs to trusted display names on the consent page. Unknown clients remain usable and are labelled unverified.

The official 00Quiz deployment recognizes these exact callbacks as of October 29, 2026:

| Callback | Consent name |
| --- | --- |
| `https://chatgpt.com/connector_platform_oauth_redirect` | ChatGPT |
| `https://claude.ai/api/mcp/auth_callback` | Claude |
| `https://claude.com/api/mcp/auth_callback` | Claude |

[OpenAI documents the stable ChatGPT callback](https://developers.openai.com/plugins/build/auth) for servers, such as this one, that advertise and return RFC 9207 issuer identification. Older or callback-specific connections may use `https://chatgpt.com/connector/oauth/{callback_id}`; add only the exact 00Quiz callback shown in the plugin's management page when needed. Do not copy another app's callback or use a wildcard. [Claude's current documentation](https://claude.com/docs/connectors/building/authentication#callback-urls) specifies the `claude.ai` address; its earlier documentation also named the `claude.com` address for a possible domain transition. Loopback callbacks remain unverified. The badge means the callback address is recognized, rather than authenticating the client by its self-supplied name. Removing a registry entry affects future consent screens and token exchanges immediately; existing grants retain their stored label.

After changing the registry, run `node scripts/smoke-verified-callbacks.mjs` from `server/`. It uses the existing synthetic plugin reviewer credential outside this checkout, checks the three consent badges and canonical client names plus a lookalike-domain rejection, then denies each flow. It never follows an external callback or issues an app/MCP access token.

Production validation on October 29, 2026 passed for all three recognized callbacks and the lookalike rejection; all test flows were denied and removed. The exact deployed registry, health endpoint and OpenAI domain-verification endpoint were also checked. The backend suite passed 67 tests and typechecking.

## REST

`GET /agent-instructions` serves public, account-independent quiz-host guidance as `{version, format, instructions}`. The version is derived from the full document content. GET/HEAD support `ETag` and `If-None-Match`, including weak validators, with `304 Not Modified` when current. Reads do not query D1. The guidance includes general-audience content limits for questions, choices, feedback, host messages and sources; user preferences do not override them. These are publishing instructions for the external agent, not an automated server-side content classifier. Edit `src/agentInstructions.ts` and deploy to update guidance; no app update, manual revision bump or copied-prompt change is needed.

| Method | Path | Purpose |
| --- | --- | --- |
| POST | `/v1/auth/apple` | Native Apple identity token/code/nonce exchange; optional initial IANA `timeZone` |
| POST | `/v1/auth/review` | Optional code exchange for an allowlisted synthetic App Review account |
| POST | `/v1/review/reset` | Restart only the synthetic reviewer account’s current quiz |
| POST | `/v1/auth/logout` | Revoke the current app credential |
| POST | `/v1/auth/delete-account` | Fresh matching Apple sign-in, token revocation, cascading data deletion |
| GET | `/v1/snapshot` | Today's redacted quiz, preferences, streaks and 90 previous quizzes |
| PATCH | `/v1/preferences` | Optional interests/language/difficulty/timeZone; omitted fields preserved |
| POST | `/v1/quizzes/:id/answers` | `{questionIndex: 0..4, choiceIndex: 0..3}`; returns updated snapshot |
| GET | `/v1/account/mcp-connections` | List active agent grants |
| DELETE | `/v1/account/mcp-connections/:id` | Revoke one agent grant |

App credentials cannot access MCP. MCP credentials cannot access REST or submit answers. Every query is tenant-scoped. Composite foreign keys also prevent cross-account answer insertion. Published packs and answers use unique constraints for concurrent/retried writes. Answer keys never reach the phone before an attempt, except for past-day review. Quizzes are closed according to the server's clock and saved IANA time zone; callers cannot pass a fictitious current date.

## MCP

Streamable HTTP JSON-RPC at `/mcp`, OAuth authorization code with S256 PKCE and resource-bound scopes `quiz:read` / `quiz:write`. Discovery is at `/.well-known/oauth-protected-resource` and `/.well-known/oauth-authorization-server`.

| Tool | Scope | Purpose |
| --- | --- | --- |
| `get_quiz_instructions` | read | Current versioned guidance; optional `knownVersion` returns `{version, changed: false}` if current, or the full document with `changed: true` |
| `get_quiz_context` | read | Preferences, local day, current quiz, streaks, topic totals over up to 90 recent quizzes, latest 7 history items, upcoming days and `agentInstructions` version/URL/tool metadata |
| `get_quiz_history` | read | Up to 90 history items with actual choices, results and explanations |
| `update_quiz_preferences` | write | Set defaults or apply user-requested changes |
| `publish_daily_quiz` | write | Publish one immutable five-question pack and its host message |

Pack input is `{day, title, hostMessage, questions}`. Each question has `{prompt, topic, choices, correctIndex, explanation, sourceURL?}`. There must be exactly five distinct prompts, four distinct choices each, and one correct index 0–3. Sources, when supplied, must use HTTPS. The server validates shape; the publishing agent is responsible for factual verification and the user's content preferences.

No server-side cron generates questions. The user schedules tool calls in their agent. No third-party AI key is required by the service.

Each run should read context and compare `agentInstructions.version` with the guidance it last read. Refresh through `get_quiz_instructions` only when new, or every run if the agent cannot persist its guidance. Version metadata rides on the existing context call; there is no extra change-polling request, subscription or persistent connection. Old prompts that already call context also receive the new version and pointer to current guidance.

### Native app setup guidance

All three existing MCP read tools add an account-scoped `setup` object alongside their original data, in both text and structured content. This includes the compact `get_quiz_instructions` response when its guidance version is unchanged. Tool names, descriptions, schemas, annotations, scopes, initialization metadata and plugin packages are unchanged. Connecting/installing a plugin does not trigger guidance; a normal read tool call does.

`setup.status` is `ready` when native Apple sign-in is recorded and the app's preferences row has been initialized. In 00Quiz, interests, language, difficulty, reminders and onboarding screens are optional; empty defaults are valid and an existing quiz is not required. `finish_setup` means native sign-in is recorded but initialization is missing. `unknown` means there is no reliable native sign-in evidence and asks whether the app is already configured. An allowlisted synthetic reviewer with initialized preferences and prepared sample packs is also `ready`, without inventing a native Apple sign-in.

Non-ready responses include `optional: true`, the App Store link, instructions to open/install 00Quiz, sign in with the same Apple account, finish setup and return to chat, and `recheck` pointing to the same tool and arguments. Agents should offer help and continue requested quiz work if declined. The plugin stays connected. These statuses never gate reads, publishing or preference changes. Setup metadata includes no account ID, email, Apple subject or sign-in timestamp.

Apply `0005_native_sign_in.sql` **before** deploying this version. The migration adds `tenants.first_native_sign_in_at` and backfills the earliest surviving valid timestamp only from `kind='app'`, `label='iOS app'`, HTTPS `/v1` credentials on Apple-backed accounts. Source history confirms only the verified native Apple exchange issued that combination. Retained expired/revoked credentials still prove historical sign-in; deleted credentials, MCP grants, browser sessions, account creation, quiz data, preference selections and synthetic reviewer credentials cannot establish it. Missing evidence stays null. The backfilled timestamp is the earliest retained evidence, not proof that an earlier sign-in never happened.

Future native sign-ins atomically initialize defaults, issue the app credential and set the marker only when null. Failed exchanges and failed transactions do not set it; subsequent logins, logout, expiry and auth cleanup do not overwrite/remove it. Dashboard/MCP sign-ins and generic/reviewer app credential issuance never set it.

Release checks: `npm run typecheck`, `npm test`, `node scripts/smoke-setup.mjs --capture-contract /tmp/00quiz-tool-contract.json` before deployment, then `node scripts/smoke-setup.mjs --contract /tmp/00quiz-tool-contract.json` after deployment. The smoke script compares the live tool listing exactly, checks optional guidance, preserved data/writes, setup transitions and account isolation using two temporary accounts, then removes them. Its fixture markers simulate native evidence; unit tests exercise verified native-login success/failure. `node scripts/smoke-review.mjs --setup-only` and `node scripts/smoke-review.mjs --plugin --setup-only` verify both prepared reviewer accounts through real OAuth without resetting quiz data or changing preferences. Only their temporary grants are revoked.

Production release on November 7, 2026: migration `0005` applied and Worker version `e019457a-0c66-46f6-b16a-c3303501adb1` deployed. The aggregate audit found 11 accounts: one native marker was backfilled from retained credentials, eight Apple-backed accounts stayed unknown, and both prepared synthetic reviewers returned ready with no native marker. The backfilled timestamp matched the earliest qualifying record. Typechecking, all 74 tests, the setup smoke, both reviewer setup smokes, and the existing production regression smoke passed. The live tool listing was identical before/after deployment (SHA-256 `4e527cc270e70a5707ee153a48d017c026bc4d3f64e41dd2044903cd14e4b068`). Temporary accounts were removed and reviewer test grants revoked. No human Apple consent round trip was performed; native success/failure and transaction rollback were tested with mocked Apple verification. Plugin packages were unchanged.

`scripts/smoke-production.mjs` checks the official deployment using a short-lived synthetic account, including publish/retry, scoring, streaks, feedback, credential separation and the OAuth redirect to Apple. It requires authenticated Wrangler, prints no raw credentials, and removes its own account in a finally block. It does not test an actual human's Apple consent round trip.

## App Review access

Reviewer access is disabled unless `REVIEW_TENANT_IDS` names a dedicated synthetic tenant. Run `node scripts/provision-review.mjs` to provision one (or `--local` for development). The raw high-entropy code is written only to ignored `../00quiz-www/.private/reviewer-access/appstore.json` (relative to the app repository root) with mode 0600; D1 stores its hash and expiry. Add the printed tenant UUID to the Worker variable, deploy after verifying Wrangler authentication, and place the code in App Store Connect’s secure reviewer password field. Never put it in notes, screenshots, source control or a distributed app binary.

Both native and MCP review sign-in require an unrevoked, unexpired code and an allowlisted tenant whose Apple subject is null. A real Apple account cannot be used even if the allowlist is misconfigured. The native exchange issues a normal app-only credential; MCP still uses resource-bound OAuth, PKCE and consent. Review access creates five fixed questions for the real local day and three completed sample days, preserves existing answers and agent-published packs, and offers a reviewer-only reset. Personal accounts never receive these fixtures.

`node scripts/smoke-review.mjs` exercises the deployed synthetic reviewer account, scoring, reset, OAuth consent, PKCE, MCP context and app/MCP credential separation. It restores today’s sample quiz and revokes only its own test grants. Removing the tenant from `REVIEW_TENANT_IDS` disables further review exchanges; revoke its existing credentials as well when retiring access.

## Post-quiz feedback

Native sessions can `PUT /v1/quizzes/:id/feedback` with `{ "message": "More nature, a little harder" }` after all five answers. Notes are trimmed, limited to 1,000 UTF-16 code units, and saved once per account-owned quiz; an empty message removes the note. Identical retries preserve the note’s timestamp. Notes cascade with account/quiz deletion and are included in snapshots and history as nullable `feedback`. Review sample reset also removes that day’s note.

MCP can read but cannot write feedback. `get_quiz_context.recentFeedback` returns up to 20 notes ordered by their latest edit, independently of its seven-item quiz history. The versioned hosted guidance tells agents to use these as requests about future quiz content, without changing published packs or silently replacing saved preferences. Apply the additive `0002_quiz_feedback.sql` migration before deploying this server. Older iOS clients ignore the added response field.

`node scripts/smoke-feedback.mjs` verifies native save/edit/remove and read-only MCP delivery against an unnoted completed quiz in the separate synthetic OpenAI account. It leaves answers, scores, streaks and preferences unchanged, removes its own temporary note and revokes its own temporary credentials. Wrangler authentication is required for cleanup.

## OpenAI plugin review

The plugin upload source and review materials are in the private sibling `../../00quiz-www/plugin-submission` directory; its README documents packaging and review status. `GET /dashboard` offers a read-only browser view of preferences, quiz progress, current questions, recent history and future quiz titles. Apple sign-in reuses the registered web Services ID and callback, with a signed ten-minute state/nonce cookie and a signed 24-hour HttpOnly browser session. These cookies are not app or MCP credentials. Every read rechecks the account; synthetic reviewer sessions also recheck the code’s revocation, expiry, allowlist and absence of an Apple subject. The dashboard cannot submit answers or edit account data. Question and host text is HTML-escaped; future question contents remain hidden.

Run `node scripts/provision-review.mjs --plugin` to provision the separate synthetic OpenAI reviewer account. Add its printed UUID alongside the existing Apple reviewer UUID in `REVIEW_TENANT_IDS`. The raw code stays only in ignored `00quiz-www/.private/reviewer-access/openai.json` (0600). Secure portal-field instructions are in ignored `00quiz-www/.private/reviewer-access/openai-instructions.md`; neither belongs in the plugin ZIP. `node plugin-submission/scripts/reset-plugin-review.mjs` (from `00quiz-www`) explicitly prepares only that OpenAI test account’s preferences, today’s answers and future packs, plus a labelled sample feedback note on a completed quiz, for another rehearsal.

`node plugin-submission/scripts/smoke-plugin-review.mjs` (from `00quiz-www`) exercises five backend contracts through actual OAuth/PKCE/consent and MCP calls, tool annotations, unsupported-tool boundaries and dashboard isolation. It restores preferences, deletes only its own created packs and revokes its own grant. Its passing status does not establish that natural-language review cases passed in ChatGPT or that a demo was recorded.

For portal domain verification, set the portal’s exact `OPENAI_APPS_CHALLENGE_TOKEN` in ignored Wrangler variables. `GET /.well-known/openai-apps-challenge` returns only that token as uncached plain text; HEAD has no body, the route is 404 while unset, and there is no trailing-slash alias. Do not invent a token or report ownership verified until OpenAI confirms it.

Reviewer operator scripts resolve credentials outside this public checkout, defaulting to the private sibling `00quiz-www/.private/reviewer-access/`. Set `QUIZ_REVIEW_ACCESS_DIR` for another private operator directory. Provisioning refuses paths inside this checkout and writes owner-only files. Submission-specific reset and smoke scripts live in `00quiz-www/plugin-submission/scripts/`.

## Credential lifetimes

New MCP OAuth grants last 365 days, supporting recurring daily quiz tasks. Native app sessions remain 90 days. Both are fixed expirations; this server does not issue refresh tokens. The OAuth `expires_in` value matches the stored deadline. Revocation and account deletion still end access immediately. Existing grants keep the expiry their client was originally given; reconnect once to obtain the longer lifetime. No migration extends older grants or revives expired/revoked credentials.

For comparison, the current sibling 00Todo and 00Food implementations both issue 30-day MCP grants and 90-day app sessions; they do not currently use a longer MCP lifetime.

## New-account email alerts

The operator can receive an email when Sign in with Apple creates a new account through the native app, an MCP connection or the web dashboard. This follows 00Todo’s Cloudflare Email Routing pattern: set `SIGNUP_ALERT_TO`, `SIGNUP_ALERT_FROM` and a `SIGNUP_ALERTS` send-email binding restricted to that verified destination in the ignored deployment configuration. The sender must belong to an onboarded domain in the same account. The sample configuration keeps this opt-in.

Only the successful insert sends a notification; repeated sign-ins, connecting another agent to an existing account and synthetic reviewer logins do not create another alert. Delivery runs with `ctx.waitUntil` after the response. Email failures are logged and never reject the signup. Notifications include the signup surface, any email Apple supplied (possibly a relay address), tenant ID and creation time; they contain no credentials.

## Optional quiz badges

Settings → Quiz badge is off by default, separately on each device. Opting in requests badge permission only and registers the device through app-authenticated `PUT /v1/account/quiz-badge-device` with `{installationId, deviceToken, environment, enabled}`. MCP credentials cannot register devices. Apply migration `0006_quiz_badges.sql` before deploying. Enable Push Notifications on the native App ID, renew the distribution profile, and use production `aps-environment` for Release and development for Debug.

Install a production, topic-specific APNs key as `APNS_KEY_ID` and `APNS_PRIVATE_KEY` Worker secrets. Its topic must match `APPLE_APP_CLIENT_ID`, and team must match `APPLE_TEAM_ID`. Keep downloaded keys outside this checkout with mode 0600. Optional `APNS_DEVELOPMENT_KEY_ID` and `APNS_DEVELOPMENT_PRIVATE_KEY` enable development builds; otherwise those registrations return 503. Never use another app’s topic-specific key.

The `QUIZ_BADGES` Durable Object binding serializes sends per account and always reads current quiz state. Publishing, native answers, preferences and sign-out trigger immediate best-effort reconciliation. The five-minute cron retries failures, activates prepublished quizzes on their saved local day, and clears yesterday’s badge after midnight (within five minutes plus Apple delivery time). The existing daily credential cleanup keeps its separate schedule. No quiz generation runs on these crons.

Payloads contain only `{aps:{badge:0|1}}`, use APNs alert push type without an alert or sound, and share a collapse identifier. Pending badges expire at the next midnight in the account’s IANA time zone. The badge is 1 for an existing unfinished five-question quiz today, otherwise 0. The fifth answer also clears the local badge immediately. Delivery is best effort through Apple; a successful APNs response does not prove physical delivery.

Only opted-in devices are stored. Delivery rechecks their app credential; disabled, revoked or expired registrations receive a final clear and are removed. Invalid APNs tokens are pruned. A registration revision prevents an old response overwriting a token rotation or opt-out. Account deletion clears all registered devices best effort, then cascades their rows. Server failures do not fail saved answers or quiz publication. App foreground refresh reconciles local badges and retries registration; permission revocation is detected on return.

Validation on November 27, 2026: 79 backend tests and typechecking passed, as did the existing production quiz/OAuth smoke and `node scripts/smoke-quiz-badges.mjs`. The latter creates only a temporary synthetic account, checks app-only opt-in and unsupported development registration, and confirms production APNs rejects and prunes an invalid synthetic token. It does not notify a human device or establish physical badge delivery. Migration 0006 and both production crons are deployed. The iPhone/iPad release archive was checked for the production push entitlement; the bundled privacy manifest also declares Device ID for app functionality, linked to account without tracking. Add this optional identifier to the App Store privacy answers before the next public submission.

## Completion-aware morning reminders

As of November 30, 2026, new iOS clients register `reminder: {hour, minute, timeZone}` or `reminder: null` on the existing app-only notification-device endpoint. Badge opt-in stays independent. Omission preserves existing reminder configuration for backward compatibility. Apply additive migration `0007_conditional_reminders.sql` before deploying. Reminder time and device IANA zone are saved per installation; a minute cron checks the chosen time and a 15-minute retry window. Changing/enabling a reminder after its time does not send an immediate retrospective alert. A successfully dispatched or skipped reminder is recorded once per device-local day; token renewal does not reset that marker.

Immediately before dispatch, the server counts today's saved answers in the account’s quiz time zone. Exactly five answers skips the reminder regardless of score. Zero through four answers, or no quiz, still permits the generic reminder. No answers, titles or quiz content appear in the alert. Payloads have no badge field, so a reminder cannot restore a cleared icon badge. Alerts expire immediately at APNs instead of being stored for late delivery; a disconnected device may miss the reminder. Apple delivery remains best effort. Devices with revoked/expired credentials or disabled reminders do not receive alerts.

On the next online app launch, existing opted-in local reminders migrate automatically after the server accepts registration. The old repeating local request is then cancelled. Turning reminders off also removes the local request immediately and syncs the opt-out. The foreground notification delegate suppresses a reminder only after confirming all five current-day answers. Completing the quiz requests the local badge clear immediately and removes the current reminder. Notification callbacks never hold the answer button, refresh or registration open. A changed badge value preempts an older pending request; a late stale callback reapplies the latest value. A watchdog permits retries if a callback never arrives. A snapshot revision prevents a refresh begun before an answer from restoring a stale unfinished quiz.

Native regression check: `swiftc ios/Sources/Models.swift ios/Sources/DemoData.swift ios/Sources/NotificationBadgeQueue.swift ios/Tests/NotificationStateTests.swift -o /tmp/00quiz-notification-tests && /tmp/00quiz-notification-tests` from the repository root. It checks all-five completion independent of score, requesting a clear despite a stalled pending-badge callback, correcting an out-of-order callback, retrying after a missing callback, and preserving unknown badge state. Backend tests cover reminder delivery for zero through five answers, missing quiz, duplicate suppression, independent badge/reminder settings, legacy registration, timezone/DST and late opt-in.

Release validation on November 30, 2026: 87 backend tests, typechecking, the native notification-state checks, the release archive and both production smokes passed. The production reminder fixture retained its skip marker with five wrong answers, then attempted APNs delivery after removing its fifth synthetic answer. No human device was notified. All temporary accounts were removed. TestFlight 1.2 (202611301200) is available to the existing internal group with automatic tester notifications and Apple silicon Mac testing enabled.

December 1, 2026 answer-button regression fix: answer submission no longer awaits the OS badge service. The callback-driven badge coordinator coalesces identical requests, immediately requests changed values, corrects late stale callbacks, and recovers after a missing callback without holding up app work. Apple push registration is requested once per process (or retried after failure), preventing `didRegister` → backend synchronization → Apple registration loops. The server reminder completion checks are unchanged.
