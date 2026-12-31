using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using CodexDeck.Services;

int failed = 0;
void Assert(string name, bool cond, string detail = "")
{
    if (cond)
    {
        Console.WriteLine($"PASS: {name}");
    }
    else
    {
        failed++;
        Console.Error.WriteLine($"FAIL: {name} {detail}");
    }
}

// 1. CodexService JSON parsing & AccountInfo edge cases
var nowUtc = new DateTimeOffset(2026, 12, 27, 0, 0, 0, TimeSpan.Zero);
var emptyList = CodexService.ParseAccountsJson("""{"accounts":[]}""", refreshApi: false, now: nowUtc);
Assert("Empty accounts list returns 0 without throwing", emptyList.Count == 0);

var sampleJson = """
{
  "accounts": [
    {
      "number": 1,
      "account_key": "user-1::ws-a",
      "email": "a@example.invalid",
      "alias": "account1",
      "plan": "plus",
      "active": false,
      "access_token_expires_at": 1700000000,
      "usage": {
        "primary": {"used_percent": 0, "window_minutes": 300, "resets_at": 1798330000},
        "secondary": {"used_percent": 25, "window_minutes": 10080, "resets_at": 1798900000},
        "reset_credits": 2,
        "refresh": {"status": "not_requested"}
      }
    },
    {
      "number": 2,
      "account_key": "user-2::ws-b",
      "email": "b@example.invalid",
      "alias": "account2",
      "plan": "prolite",
      "active": true,
      "usage": {
        "primary": {"used_percent": 69, "window_minutes": 10080, "resets_at": 1798900000},
        "secondary": null,
        "refresh": {"status": "ok"}
      }
    },
    {
      "number": 3,
      "account_key": "user-3::ws-c",
      "email": "c@example.invalid",
      "alias": "accounting",
      "plan": "team",
      "active": false,
      "usage": {
        "primary": {"used_percent": 10, "window_minutes": 300, "resets_at": 1798330000},
        "refresh": {"status": "http_error", "http_status": 401}
      }
    }
  ]
}
""";
var parsed = CodexService.ParseAccountsJson(sampleJson, refreshApi: false, now: nowUtc);
Assert("Parsed 3 accounts", parsed.Count == 3);
Assert("Account 1 displayName == 账号 1", parsed[0].DisplayName == "账号 1");
Assert("Account 1 reset_credits == 2", parsed[0].ResetCredits == 2);
Assert("Account 1 offline expired token not falsely flagged", !parsed[0].NeedsRelogin);
Assert("Account 2 Pro Lite planDisplay", parsed[1].PlanDisplay == "Pro Lite");
Assert("Account 2 Pro Lite has no 5h window, weekly == 31%", parsed[1].FiveHourRemaining is null && parsed[1].WeeklyRemaining == 31);
Assert("Account 2 verified active", parsed[1].IsVerifiedActive(parsed) && !parsed[0].IsVerifiedActive(parsed));
Assert("Account 3 'accounting' not mangled", parsed[2].DisplayName == "accounting");
Assert("Account 3 HTTP 401 flagged NeedsRelogin", parsed[2].NeedsRelogin);

// Smart low-quota recommendation test
var lowActive = new AccountInfo(1, "k1", "account1", "a@x.invalid", "plus", true, 95, null, 20, null);
var richBackup = new AccountInfo(2, "k2", "account2", "b@x.invalid", "plus", false, 10, null, 10, null);
var rec = CodexService.RecommendSwitchTarget(new List<AccountInfo> { lowActive, richBackup });
Assert("RecommendSwitchTarget suggests richBackup when active <= 10%", rec?.AccountKey == "k2");
var healthyActive = new AccountInfo(1, "k1", "account1", "a@x.invalid", "plus", true, 30, null, 20, null);
Assert("RecommendSwitchTarget is null when active healthy", CodexService.RecommendSwitchTarget(new List<AccountInfo> { healthyActive, richBackup }) is null);

// 2. AppFormat cross-year reset text
var dec27 = new DateTimeOffset(2026, 12, 27, 0, 0, 0, TimeSpan.FromHours(8));
var jan02 = new DateTimeOffset(2027, 1, 2, 23, 59, 0, TimeSpan.FromHours(8));
var crossYear = AppFormat.ResetText(jan02.ToUnixTimeSeconds(), dec27);
Assert("Cross-year within 180d omits 4-digit year", crossYear is not null && !crossYear.Contains("2027年") && crossYear.Contains("重置"), $"got {crossYear}");
Assert("Past resetText returns 待刷新", AppFormat.ResetText(dec27.AddMinutes(-5).ToUnixTimeSeconds(), dec27) == "待刷新");

// 3. TokenStatsService dedup, pricing, giant line byte-offset accuracy & incremental append
var tmpDir = Path.Combine(Path.GetTempPath(), $"lumo-win-test-{Guid.NewGuid():N}");
Directory.CreateDirectory(tmpDir);
try
{
    var sessionFile = Path.Combine(tmpDir, "rollout-test.jsonl");
    var cacheFile = Path.Combine(tmpDir, "cache.json");
    var todayIso = DateTimeOffset.Now.ToString("O");
    var giantBlob = new string('A', 400_000); // > 256KB buffer & > 64KB max tracked line!
    var sb = new StringBuilder();
    sb.AppendLine($"{{\"timestamp\":\"{todayIso}\",\"type\":\"turn_context\",\"payload\":{{\"model\":\"gpt-5.4\"}}}}");
    sb.AppendLine($"{{\"timestamp\":\"{todayIso}\",\"type\":\"tool_output\",\"payload\":\"{giantBlob}\"}}");
    sb.AppendLine($"{{\"timestamp\":\"{todayIso}\",\"type\":\"event_msg\",\"payload\":{{\"type\":\"token_count\",\"info\":{{\"total_token_usage\":{{\"input_tokens\":1000000,\"cached_input_tokens\":800000,\"output_tokens\":100000,\"total_tokens\":1100000}}}}}}}}");
    // Duplicate event must be skipped
    sb.AppendLine($"{{\"timestamp\":\"{todayIso}\",\"type\":\"event_msg\",\"payload\":{{\"type\":\"token_count\",\"info\":{{\"total_token_usage\":{{\"input_tokens\":1000000,\"cached_input_tokens\":800000,\"output_tokens\":100000,\"total_tokens\":1100000}}}}}}}}");
    // Second turn: +200k cached input, +50k output -> total 1.35M, cost $3.00
    sb.AppendLine($"{{\"timestamp\":\"{todayIso}\",\"type\":\"event_msg\",\"payload\":{{\"type\":\"token_count\",\"info\":{{\"total_token_usage\":{{\"input_tokens\":1200000,\"cached_input_tokens\":1000000,\"output_tokens\":150000,\"total_tokens\":1350000}}}}}}}}");
    File.WriteAllText(sessionFile, sb.ToString());

    var s1 = TokenStatsService.LoadSummary(7, DateTimeOffset.Now, new[] { tmpDir }, cacheFile);
    Assert("TokenStats giant line + dedup total == 1.35M", s1.Today.TotalTokens == 1_350_000, $"got {s1.Today.TotalTokens}");
    Assert("TokenStats cost == $3.00", Math.Abs(s1.Today.EstimatedCostUsd - 3.00) < 0.001, $"got {s1.Today.EstimatedCostUsd}");

    // Cache hit produces identical result
    var s2 = TokenStatsService.LoadSummary(7, DateTimeOffset.Now, new[] { tmpDir }, cacheFile);
    Assert("TokenStats warm cache matches", s2.Today.TotalTokens == s1.Today.TotalTokens);

    // Incremental append after giant line verifies byte-exact offset!
    File.AppendAllText(sessionFile,
        $"{{\"timestamp\":\"{todayIso}\",\"type\":\"event_msg\",\"payload\":{{\"type\":\"token_count\",\"info\":{{\"total_token_usage\":{{\"input_tokens\":1400000,\"cached_input_tokens\":1200000,\"output_tokens\":200000,\"total_tokens\":1600000}}}}}}}}\n");
    var s3 = TokenStatsService.LoadSummary(31, DateTimeOffset.Now, new[] { tmpDir }, cacheFile);
    Assert("TokenStats incremental append == 1.60M", s3.Today.TotalTokens == 1_600_000, $"got {s3.Today.TotalTokens}");
    Assert("TokenStats incremental cost == $3.80", Math.Abs(s3.Today.EstimatedCostUsd - 3.80) < 0.001, $"got {s3.Today.EstimatedCostUsd}");
    Assert("TokenStats per-model breakdown captures gpt-5.4", s3.Models7d.Count == 1 && s3.Models7d[0].Model == "gpt-5.4" && s3.ModelsMonth.Count == 1);

    // 4. TiboService parsing & Chinese polish
    Assert("Tibo CleanQuote strips URL", TiboService.CleanQuote("Hello https://t.co/abc world") == "Hello world");
    var polished = TiboService.PolishChineseTranslation("主要是传播。第二次重置将于明天下午 4 点（太平洋标准时间）着陆。享受假期。");
    Assert("Tibo PolishChineseTranslation", polished.Contains("大部分账号已同步生效") && polished.Contains("第二波全员重置") && polished.Contains("到账") && polished.Contains("祝假期愉快"));
    Assert("Tibo ContainsMostlyChinese", TiboService.ContainsMostlyChinese(polished) && !TiboService.ContainsMostlyChinese("Mostly propagated."));

    // 5. UpdateService security, SemVer, staging & tamper rejection
    Assert("UpdateService rejects remote HTTP", !UpdateService.IsAllowedUpdateUrl("http://evil.example.com/latest.json"));
    Assert("UpdateService allows HTTPS", UpdateService.IsAllowedUpdateUrl("https://github.com/lumofyi/lumo-codex-deck/releases/latest/download/latest.json"));
    Assert("UpdateService allows loopback HTTP", UpdateService.IsAllowedUpdateUrl("http://127.0.0.1:18888/latest.json"));
    Assert("UpdateService SemVer compare", UpdateService.IsNewerVersion("v1.9.0", "1.8.2") && !UpdateService.IsNewerVersion("1.8.2", "1.8.2"));

    // End-to-end staging test with ephemeral loopback TcpListener (zero URLACL / port collision)
    var payload = Encoding.UTF8.GetBytes("mock-zip-bytes-for-sha256");
    var sha = UpdateService.ComputeSha256Hex(payload);
    var tcp = new TcpListener(IPAddress.Loopback, 0);
    tcp.Start();
    var port = ((IPEndPoint)tcp.LocalEndpoint).Port;
    var serverTask = Task.Run(async () =>
    {
        try
        {
            for (int req = 0; req < 2; req++)
            {
                using var client = await tcp.AcceptTcpClientAsync();
                using var stream = client.GetStream();
                var reqBuf = new byte[4096];
                _ = await stream.ReadAsync(reqBuf);
                var header = Encoding.ASCII.GetBytes($"HTTP/1.1 200 OK\r\nContent-Length: {payload.Length}\r\nConnection: close\r\n\r\n");
                await stream.WriteAsync(header);
                await stream.WriteAsync(payload);
                await stream.FlushAsync();
            }
        }
        finally
        {
            tcp.Stop();
        }
    });

    var pendingDir = Path.Combine(tmpDir, "pending");
    var asset = new UpdateManifest.PlatformAsset { Url = $"http://127.0.0.1:{port}/update.zip", Sha256 = sha };
    var staged = await UpdateService.StageUpdateAsync("9.9.9", asset, "测试更新日志", pendingDir);
    var loaded = UpdateService.LoadPendingUpdate(pendingDir, "1.9.0");
    Assert("UpdateService stage + load pending verified", loaded is not null && loaded.Version == "9.9.9" && loaded.ReleaseNotes == "测试更新日志");

    // Tampered SHA-256 must throw
    var badAsset = new UpdateManifest.PlatformAsset { Url = $"http://127.0.0.1:{port}/update.zip", Sha256 = new string('0', 64) };
    bool rejected = false;
    try { await UpdateService.StageUpdateAsync("9.9.8", badAsset, null, Path.Combine(tmpDir, "pending2")); }
    catch (InvalidOperationException) { rejected = true; }
    Assert("UpdateService rejects tampered SHA-256", rejected);
    await serverTask;

    // 6. QuotaHistoryService: overnight drop to 27%, concurrent reset jitter suppression, 100% jump & persistence
    var qNow = DateTimeOffset.UtcNow;
    var qEnd = (double)qNow.ToUnixTimeSeconds();
    var qSamples = new List<QuotaSamplePoint>
    {
        new(qEnd - 12 * 3600, null, 95, null),
        new(qEnd - 8 * 3600, null, 62, null),
        new(qEnd - 4 * 3600, null, 27, null),
        new(qEnd - 3 * 3600 - 300, null, 100, null),
        new(qEnd - 3 * 3600 - 180, null, 27, null),  // stale concurrent session jitter
        new(qEnd - 3 * 3600 - 60, null, 100, null),
        new(qEnd - 3600, null, 84, null)
    };
    var qSeries = QuotaHistoryService.BuildSeries(qSamples, QuotaTrendRange.Hours24, QuotaWindowMetric.Weekly, qNow);
    Assert("QuotaHistory detects min 27%", qSeries.MinPoint?.Remaining == 27, $"got {qSeries.MinPoint?.Remaining}");
    Assert("QuotaHistory merges concurrent jitter to 1 reset", qSeries.Resets.Count == 1 && qSeries.Resets[0].FromRemaining == 27 && qSeries.Resets[0].ToRemaining == 100, $"resets={qSeries.Resets.Count}");
    Assert("QuotaHistory latest remaining == 84%", qSeries.LatestPoint?.Remaining == 84);

    // Vertical step before reset jumps & long silent drops (no fake upward slope)
    var q7Series = QuotaHistoryService.BuildSeries(new List<QuotaSamplePoint>
    {
        new(qEnd - 30 * 3600, null, 6, null),
        new(qEnd - 20 * 3600, null, 100, null)
    }, QuotaTrendRange.Days7, QuotaWindowMetric.Weekly, qNow);
    var pLow = new QuotaChartPoint(qEnd - 30 * 3600, 6, false, true);
    var pReset = new QuotaChartPoint(qEnd - 20 * 3600, 100, true, false);
    var pBurn = new QuotaChartPoint(qEnd - 19 * 3600, 92, false, false);
    var pSilentDrop = new QuotaChartPoint(qEnd - 14 * 3600, 18, false, false);
    Assert("QuotaHistory steps vertically on reset jump", q7Series.ShouldStepBefore(pLow, pReset));
    Assert("QuotaHistory stays diagonal on normal burn", !q7Series.ShouldStepBefore(pReset, pBurn));
    Assert("QuotaHistory steps vertically on long silent drop", q7Series.ShouldStepBefore(pReset, pSilentDrop));
    double midTs = (qEnd - 30 * 3600 + qEnd - 20 * 3600) / 2.0;
    Assert("QuotaHistory cursor stays on flat low plateau before reset", q7Series.NearestPoint(midTs, 600)?.Remaining == 6);
    Assert("QuotaHistory cursor snaps to peak near reset vertical", q7Series.NearestPoint(qEnd - 20 * 3600 - 120, 600)?.Remaining == 100);

    var qHistPath = Path.Combine(tmpDir, "quota-history.json");
    QuotaHistoryService.RecordAppSnapshot(new List<AccountInfo> { lowActive }, qNow, qHistPath);
    var qLoaded = QuotaHistoryService.LoadMergedSamples(qNow, qHistPath, Array.Empty<string>(), Path.Combine(tmpDir, "qcache.json"));
    Assert("QuotaHistory persists app snapshot", qLoaded.Count == 1 && qLoaded[0].FiveHourRemaining == 5 && qLoaded[0].WeeklyRemaining == 80);

    // 7. WakeUpService: filename mapping, schedule window, dedup, skip-active, and multi-account non-intrusive ping
    var sampleKey = "user-VTmlKEG3aJSSzKSyxq4Is18j::ac8ea461-bf8a-4856-ab9a-984bf065e75c";
    Assert("WakeUpService maps URL-safe base64 auth file",
        WakeUpService.AuthFileName(sampleKey) == "dXNlci1WVG1sS0VHM2FKU1N6S1N5eHE0SXMxOGo6OmFjOGVhNDYxLWJmOGEtNDg1Ni1hYjlhLTk4NGJmMDY1ZTc1Yw.auth.json");

    var localNow = DateTimeOffset.Now;
    var t0755 = new DateTimeOffset(localNow.Year, localNow.Month, localNow.Day, 7, 55, 0, localNow.Offset);
    var t0805 = new DateTimeOffset(localNow.Year, localNow.Month, localNow.Day, 8, 5, 0, localNow.Offset);
    var t1300 = new DateTimeOffset(localNow.Year, localNow.Month, localNow.Day, 13, 0, 0, localNow.Offset);
    var todayStr = TokenStatsService.DayKey(t0805);
    Assert("WakeUpService does not fire before scheduled time", !WakeUpService.ShouldTriggerScheduledWakeUp(true, 8, 0, null, t0755));
    Assert("WakeUpService fires inside scheduled window", WakeUpService.ShouldTriggerScheduledWakeUp(true, 8, 0, null, t0805));
    Assert("WakeUpService deduplicates same day", !WakeUpService.ShouldTriggerScheduledWakeUp(true, 8, 0, todayStr, t0805));
    Assert("WakeUpService does not fire after 4h grace window", !WakeUpService.ShouldTriggerScheduledWakeUp(true, 8, 0, null, t1300));
    Assert("WakeUpService respects disabled toggle", !WakeUpService.ShouldTriggerScheduledWakeUp(false, 8, 0, null, t0805));

    var fakeHome = Path.Combine(tmpDir, "fake-codex-home");
    var fakeAccts = Path.Combine(fakeHome, "accounts");
    Directory.CreateDirectory(fakeAccts);
    foreach (var (k, tok) in new[] { ("user-fresh::acct-fresh", "tok-fresh"), ("user-busy::acct-busy", "tok-busy") })
    {
        var json = JsonSerializer.Serialize(new { tokens = new { access_token = tok, account_id = k.Split("::")[1] } });
        File.WriteAllText(Path.Combine(fakeAccts, WakeUpService.AuthFileName(k)), json);
    }
    var freshAcc = new AccountInfo(1, "user-fresh::acct-fresh", "主力号", "a@x.invalid", "plus", true, 0, null, 10, null);
    var busyAcc = new AccountInfo(2, "user-busy::acct-busy", "备用号", "b@x.invalid", "plus", false, 15, null, 20, null);

    var pinged = new List<string>();
    var schedBatch = await WakeUpService.RunWakeUpBatchAsync(
        new List<AccountInfo> { freshAcc, busyAcc },
        WakeUpTargetScope.AllAccounts,
        skipIfAlreadyActive: true,
        codexHome: fakeHome,
        pinger: creds => { pinged.Add(creds.AccessToken); return Task.FromResult("gpt-6.3-astra"); }
    );
    Assert("WakeUpService scheduled batch pings fresh and skips active 5h",
        schedBatch.SucceededCount == 1 && schedBatch.SkippedCount == 1 && schedBatch.FailedCount == 0 && pinged.Count == 1 && pinged[0] == "tok-fresh");

    pinged.Clear();
    var manualBatch = await WakeUpService.RunWakeUpBatchAsync(
        new List<AccountInfo> { freshAcc, busyAcc },
        WakeUpTargetScope.AllAccounts,
        skipIfAlreadyActive: false,
        codexHome: fakeHome,
        pinger: creds => { pinged.Add(creds.AccessToken); return Task.FromResult("gpt-6.3-astra"); }
    );
    Assert("WakeUpService manual batch pings all accounts",
        manualBatch.SucceededCount == 2 && manualBatch.SkippedCount == 0 && pinged.Count == 2);

    // 8. SeamlessSwitchEngine: zero-threshold exhausted switch + resetFirst / priorityOrder / depletedOnly + anti-ban guardrails
    var relayNow = DateTimeOffset.UtcNow;
    double relayTs = relayNow.ToUnixTimeSeconds();
    var exhaustedAcc = new AccountInfo(1, "u1", "主力号", "a@x.invalid", "plus", true, 100, relayTs + 7200, 30, relayTs + 5 * 86400);
    var healthyBackup = new AccountInfo(2, "u2", "备用号", "b@x.invalid", "plus", false, 10, relayTs + 14400, 15, relayTs + 6 * 86400);
    var pair = new List<AccountInfo> { exhaustedAcc, healthyBackup };

    var proLiteActive = new AccountInfo(2, "pro2", "account2", "p@x.invalid", "prolite", true, null, null, 30, relayTs + 6 * 86400);
    var plusFresh = new AccountInfo(1, "plus1", "account1", "a@x.invalid", "plus", false, 0, relayTs + 4 * 3600, 10, relayTs + 5 * 86400);
    var expiringSoon = new AccountInfo(3, "exp3", "快过期号", "e@x.invalid", "prolite", false, null, null, 40, relayTs + 2 * 3600);
    var poolPair = new List<AccountInfo> { plusFresh, proLiteActive };

    Assert("AutoRelay disabled returns NotNeeded",
        SeamlessSwitchEngine.EvaluateAutoRelay(false, pair, new(), false, relayNow).Kind == AutoRelayOutcomeKind.NotNeeded);
    Assert("AutoRelay blocked while session busy",
        SeamlessSwitchEngine.EvaluateAutoRelay(true, pair, new(), true, relayNow).Kind == AutoRelayOutcomeKind.Blocked);
    Assert("AutoRelay exhausted dedup blocked within 60s",
        SeamlessSwitchEngine.EvaluateAutoRelay(true, pair, new() { relayTs - 20 }, false, relayNow).Kind == AutoRelayOutcomeKind.Blocked);
    Assert("AutoRelay proactive resetFirst blocked during 15m cooldown",
        SeamlessSwitchEngine.EvaluateAutoRelay(true, poolPair, new() { relayTs - 300 }, false, relayNow, AutoRelayStrategy.ResetFirst).Kind == AutoRelayOutcomeKind.Blocked);
    Assert("AutoRelay proactive resetFirst blocked at 2/hour cap",
        SeamlessSwitchEngine.EvaluateAutoRelay(true, poolPair, new() { relayTs - 3200, relayTs - 1200 }, false, relayNow, AutoRelayStrategy.ResetFirst).Kind == AutoRelayOutcomeKind.Blocked);
    var okDecision = SeamlessSwitchEngine.EvaluateAutoRelay(true, pair, new(), false, relayNow);
    Assert("AutoRelay approves healthy backup on 0% depletion",
        okDecision.Kind == AutoRelayOutcomeKind.ShouldRelay && okDecision.Target?.AccountKey == "u2");
    var resetFirstDec = SeamlessSwitchEngine.EvaluateAutoRelay(true, poolPair, new(), false, relayNow, AutoRelayStrategy.ResetFirst);
    Assert("AutoRelay resetFirst prioritizes Plus 5h over 6d Pro Lite",
        resetFirstDec.Kind == AutoRelayOutcomeKind.ShouldRelay && resetFirstDec.Target?.AccountKey == "plus1");
    var expDec = SeamlessSwitchEngine.EvaluateAutoRelay(true, new List<AccountInfo> { plusFresh, proLiteActive, expiringSoon }, new(), false, relayNow, AutoRelayStrategy.ResetFirst);
    Assert("AutoRelay resetFirst picks 2h-expiring account ahead of 4h 5h window",
        expDec.Kind == AutoRelayOutcomeKind.ShouldRelay && expDec.Target?.AccountKey == "exp3");
    var prioDec = SeamlessSwitchEngine.EvaluateAutoRelay(true, poolPair, new(), false, relayNow, AutoRelayStrategy.PriorityOrder, preferredAccountKey: "plus1");
    Assert("AutoRelay priorityOrder returns to pinned preferred account",
        prioDec.Kind == AutoRelayOutcomeKind.ShouldRelay && prioDec.Target?.AccountKey == "plus1");
    Assert("AutoRelay depletedOnly stays idle while quota remains",
        SeamlessSwitchEngine.EvaluateAutoRelay(true, poolPair, new(), false, relayNow, AutoRelayStrategy.DepletedOnly).Kind == AutoRelayOutcomeKind.NotNeeded);
    Assert("SeamlessSwitchEngine builds ws://127.0.0.1 args",
        SeamlessSwitchEngine.BuildAppServerArguments(18791).Contains("ws://127.0.0.1:18791"));
    using var isolatedSeamless = new SeamlessSwitchEngine(Path.Combine(tmpDir, "seamless-test.json"));
    Assert("SeamlessSwitchEngine startup reconcile safe when empty", !isolatedSeamless.ReconcileExistingServerOnStartup());
    Assert("SeamlessSwitchEngine stopIfUnattached false when idle", !isolatedSeamless.StopServerIfUnattached());
    _ = SeamlessSwitchEngine.IsDesktopAppRunning();
    Assert("SeamlessSwitchEngine IsDesktopAppRunning safe", true);

    var polishedTibo = TiboService.PolishChineseTranslation("再加上重置有点卡住（太平洋标准时间），已传播。");
    Assert("TiboService polishes Plus reset Chinese translation",
        polishedTibo == "Plus 重置有点卡住（太平洋时间），已同步生效。", $"got {polishedTibo}");

    using var guardedSeamless = new SeamlessSwitchEngine(Path.Combine(tmpDir, "seamless-guard-test.json"));
    Assert("Seamless guard inactive initially", !guardedSeamless.IsTransitioningOrInGracePeriod);
    guardedSeamless.BeginTransition(30);
    Assert("Seamless guard active during transition", guardedSeamless.IsTransitioningOrInGracePeriod && !guardedSeamless.StopServerIfUnattached());
    guardedSeamless.EndTransition(20);
    Assert("Seamless guard stays active during grace period", guardedSeamless.IsTransitioningOrInGracePeriod && !guardedSeamless.StopServerIfUnattached());
    guardedSeamless.EndTransition(0);
    Assert("Seamless guard clears cleanly", !guardedSeamless.IsTransitioningOrInGracePeriod);
    Assert("IsServerHttpReady false on closed port", !SeamlessSwitchEngine.IsServerHttpReady(19999));

    // 9. Sleep-gap reset timestamp calibration (Tibo global reset & scheduled resets_at)
    var calNow = DateTimeOffset.UtcNow;
    double calEnd = calNow.ToUnixTimeSeconds();
    double tPre = calEnd - 4 * 3600;
    double tTibo = tPre + 18 * 60;
    double tWake = tPre + 44 * 60;
    var tiboSleepSamples = new List<QuotaSamplePoint>
    {
        new(tPre - 1800, null, 5, null, null, calEnd + 5 * 86400),
        new(tPre, null, 0, null, null, calEnd + 5 * 86400),
        new(tWake, null, 100, null, null, calEnd + 7 * 86400),
        new(tWake + 1800, null, 92, null, null, calEnd + 7 * 86400)
    };
    var tiboCalSeries = QuotaHistoryService.BuildSeries(tiboSleepSamples, QuotaTrendRange.Hours24, QuotaWindowMetric.Weekly, calNow, new[] { tTibo });
    Assert("QuotaHistory calibrates sleep-gap reset to exact Tibo timestamp",
        tiboCalSeries.Resets.Count == 1
        && Math.Abs(tiboCalSeries.Resets[0].Timestamp - tTibo) < 2
        && tiboCalSeries.Resets[0].Source == QuotaResetSource.TiboGlobal
        && tiboCalSeries.Resets[0].ObservedAt == tWake);

    double tNatPre = calEnd - 9 * 3600;
    double tNatSched = calEnd - 7 * 3600;
    double tNatWake = calEnd - 2 * 3600;
    var natSleepSamples = new List<QuotaSamplePoint>
    {
        new(tNatPre, 12, 50, null, tNatSched, null),
        new(tNatWake, 100, 50, null, tNatWake + 5 * 3600, null)
    };
    var natCalSeries = QuotaHistoryService.BuildSeries(natSleepSamples, QuotaTrendRange.Hours24, QuotaWindowMetric.FiveHour, calNow);
    Assert("QuotaHistory calibrates sleep-gap natural reset to official resets_at",
        natCalSeries.Resets.Count == 1
        && Math.Abs(natCalSeries.Resets[0].Timestamp - tNatSched) < 2
        && natCalSeries.Resets[0].Source == QuotaResetSource.ScheduledWindow);

    // 10. Per-account isolation: switching from acct-2 (71%) to acct-1 (100%) must NEVER fabricate a reset
    var mixedAccountSamples = new List<QuotaSamplePoint>
    {
        new(calEnd - 3600, null, 76, "acct-2"),
        new(calEnd - 1800, null, 71, "acct-2"),
        new(calEnd - 600, 100, 100, "acct-1")
    };
    var acct2Ser = QuotaHistoryService.BuildSeries(mixedAccountSamples, QuotaTrendRange.Hours24, QuotaWindowMetric.Weekly, calNow, accountKey: "acct-2");
    Assert("QuotaHistory isolates acct-2 without acct-1 100% spike", acct2Ser.Resets.Count == 0 && acct2Ser.LatestPoint?.Remaining == 71);
    var acct1Ser = QuotaHistoryService.BuildSeries(mixedAccountSamples, QuotaTrendRange.Hours24, QuotaWindowMetric.Weekly, calNow, accountKey: "acct-1");
    Assert("QuotaHistory isolates acct-1 to its own samples", acct1Ser.Resets.Count == 0 && acct1Ser.LatestPoint?.Remaining == 100);
    var unfiltSer = QuotaHistoryService.BuildSeries(mixedAccountSamples, QuotaTrendRange.Hours24, QuotaWindowMetric.Weekly, calNow);
    Assert("QuotaHistory never counts cross-account jump as reset even unfiltered", unfiltSer.Resets.Count == 0);

    // 11. Live desktop account detection (detects auth.json vs live Codex Desktop desync without false positives)
    var liveDir = Path.Combine(tmpDir, "live-detect");
    Directory.CreateDirectory(liveDir);
    var fakeAuth = Path.Combine(liveDir, "auth.json");
    File.WriteAllText(fakeAuth, "{}");
    File.SetLastWriteTimeUtc(fakeAuth, DateTime.UtcNow.AddHours(-1));
    var liveSess = Path.Combine(liveDir, "rollout-live.jsonl");
    var liveNowIso = DateTimeOffset.UtcNow.ToString("O");
    File.WriteAllText(liveSess, $"{{\"timestamp\":\"{liveNowIso}\",\"type\":\"session_meta\",\"payload\":{{\"creator_user_id\":\"u-live\",\"creator_account_id\":\"a-live\",\"originator\":\"Codex Desktop\"}}}}\n");
    Assert("DetectLiveDesktopAccountKey finds live desktop session newer than auth.json",
        QuotaHistoryService.DetectLiveDesktopAccountKey(DateTimeOffset.UtcNow, fakeAuth, new[] { liveDir }) == "u-live::a-live");
    File.SetLastWriteTimeUtc(fakeAuth, DateTime.UtcNow.AddSeconds(30));
    Assert("DetectLiveDesktopAccountKey ignores sessions older than auth.json",
        QuotaHistoryService.DetectLiveDesktopAccountKey(DateTimeOffset.UtcNow, fakeAuth, new[] { liveDir }) is null);

    // 12. TokenStatsService v4 analytics breakdown (project/account/model/hourly/forecast) & ThemeSkinCatalog
    var v4Dir = Path.Combine(tmpDir, "analytics-v4");
    Directory.CreateDirectory(v4Dir);
    var v4File = Path.Combine(v4Dir, "rollout-v4.jsonl");
    var v4Cache = Path.Combine(v4Dir, "cache-v4.json");
    var v4Iso = DateTimeOffset.Now.ToString("O");
    var v4Content = string.Join("\n", new[]
    {
        $"{{\"timestamp\":\"{v4Iso}\",\"type\":\"session_meta\",\"payload\":{{\"cwd\":\"C:\\\\work\\\\my-awesome-app\",\"creator_user_id\":\"u-bill\",\"creator_account_id\":\"a-bill\"}}}}",
        $"{{\"timestamp\":\"{v4Iso}\",\"type\":\"turn_context\",\"payload\":{{\"model\":\"gpt-5.4\"}}}}",
        $"{{\"timestamp\":\"{v4Iso}\",\"type\":\"event_msg\",\"payload\":{{\"type\":\"token_count\",\"info\":{{\"total_token_usage\":{{\"input_tokens\":1000000,\"cached_input_tokens\":900000,\"output_tokens\":100000,\"total_tokens\":1100000}}}}}}}}"
    }) + "\n";
    File.WriteAllText(v4File, v4Content);
    var v4Sum = TokenStatsService.LoadSummary(31, DateTimeOffset.Now, new[] { v4Dir }, v4Cache);
    var v4Bd = v4Sum.BreakdownFor("month");
    Assert("TokenStats v4 extracts project cwd", v4Bd.Projects.Count == 1 && v4Bd.Projects[0].DisplayName == "my-awesome-app");
    Assert("TokenStats v4 extracts account key", v4Bd.Accounts.Count == 1 && v4Bd.Accounts[0].AccountKey == "u-bill::a-bill");
    Assert("TokenStats v4 extracts model", v4Bd.Models.Count == 1 && v4Bd.Models[0].Model == "gpt-5.4");
    Assert("TokenStats v4 extracts 24h hourly buckets", v4Bd.Hourly.Count == 24 && v4Bd.Hourly.Sum(h => h.TotalTokens) == 1_100_000);
    Assert("TokenStats v4 calculates prompt cache savings", v4Bd.CacheSavedUsd > 1.5);
    Assert("TokenStats v4 forecast >= actual", v4Sum.Forecast.MonthForecastUsd >= v4Sum.Forecast.MonthActualUsd);
    Assert("ThemeSkinCatalog exposes 6 skins with obsidianGold ForceDark",
        ThemeSkinCatalog.All.Length == 6
        && ThemeSkinCatalog.ParseSkin("lumoCrimson") == AppThemeSkin.LumoCrimson
        && ThemeSkinCatalog.PaletteFor(AppThemeSkin.ObsidianGold).ForceDark
        && ThemeSkinCatalog.ParseAppearance("dark") == AppAppearanceMode.Dark);

    // 13. CodexCleanerService, CodexConfigService, CodexHealthService & SessionHistoryService
    var kitHome = Path.Combine(tmpDir, "kit-codex-home");
    Directory.CreateDirectory(Path.Combine(kitHome, "visualizations"));
    Directory.CreateDirectory(Path.Combine(kitHome, "computer-use", ".refresh-abc"));
    Directory.CreateDirectory(Path.Combine(kitHome, "computer-use", "Codex Computer Use.app"));
    Directory.CreateDirectory(Path.Combine(kitHome, "thread-writer-locks"));
    Directory.CreateDirectory(Path.Combine(kitHome, "sessions"));

    var oldUtc = DateTime.UtcNow.AddDays(-20);
    var oldViz = Path.Combine(kitHome, "visualizations", "old-shot.png");
    File.WriteAllBytes(oldViz, new byte[4096]);
    File.SetLastWriteTimeUtc(oldViz, oldUtc);
    var refDir = Path.Combine(kitHome, "computer-use", ".refresh-abc");
    File.WriteAllBytes(Path.Combine(refDir, "tmp.bin"), new byte[2048]);
    Directory.SetLastWriteTimeUtc(refDir, oldUtc);
    var keepAuth = Path.Combine(kitHome, "auth.json");
    File.WriteAllText(keepAuth, "{}");
    var keepApp = Path.Combine(kitHome, "computer-use", "Codex Computer Use.app", "bin");
    File.WriteAllText(keepApp, "app");

    Assert("Cleaner blocks auth.json & .app bundle",
        !CodexCleanerService.IsSafeToClean(keepAuth, kitHome) && !CodexCleanerService.IsSafeToClean(keepApp, kitHome) && CodexCleanerService.IsSafeToClean(oldViz, kitHome));
    var scanRes = CodexCleanerService.Scan(14, DateTimeOffset.Now, kitHome);
    Assert("Cleaner detects reclaimable visualizations & refresh dirs", scanRes.TotalReclaimableBytes >= 6144);
    var cleanOut = CodexCleanerService.Clean(scanRes.Categories.Where(c => c.Category is CodexCleanCategoryId.Visualizations or CodexCleanCategoryId.ComputerUseRefresh), kitHome);
    Assert("Cleaner removes only safe items & preserves auth/.app", cleanOut.RemovedItems >= 2 && File.Exists(keepAuth) && File.Exists(keepApp));

    var sampleToml = "model = \"gpt-5.3-codex\"\nmodel_reasoning_effort = \"medium\"\n\n[mcp_servers.node_repl]\ncommand = \"/bin/node_repl\"\n\n[mcp_servers.node_repl.env]\nFOO = \"bar\"\n\n[mcp_servers.pachat]\nurl = \"https://pachat.ai/mcp\"\nenabled = false\n";
    File.WriteAllText(Path.Combine(kitHome, "config.toml"), sampleToml);
    var cSnap1 = CodexConfigService.LoadSnapshot(kitHome);
    Assert("ConfigCenter parses model + 2 MCP servers (ignoring .env)",
        cSnap1.Model == "gpt-5.3-codex" && cSnap1.McpServers.Count == 2 && cSnap1.McpServers[0].Enabled && !cSnap1.McpServers[1].Enabled);
    CodexConfigService.SetMcpEnabled("node_repl", false, kitHome);
    CodexConfigService.SetMcpEnabled("pachat", true, kitHome);
    CodexConfigService.UpdateCoreModelSettings("gpt-6.3-astra", "xhigh", kitHome);
    var cSnap2 = CodexConfigService.LoadSnapshot(kitHome);
    Assert("ConfigCenter surgical TOML edit updates keys & preserves .env",
        cSnap2.Model == "gpt-6.3-astra" && cSnap2.ReasoningEffort == "xhigh"
        && !cSnap2.McpServers.First(m => m.Name == "node_repl").Enabled
        && cSnap2.McpServers.First(m => m.Name == "pachat").Enabled
        && File.ReadAllText(Path.Combine(kitHome, "config.toml")).Contains("FOO = \"bar\"")
        && File.Exists(Path.Combine(kitHome, "config.toml.codexdeck.bak")));

    var staleLock = Path.Combine(kitHome, "thread-writer-locks", "dead.lock");
    File.WriteAllText(staleLock, "1");
    File.SetLastWriteTimeUtc(staleLock, DateTime.UtcNow.AddHours(-5));
    var hRep = CodexHealthService.RunDiagnostics(true, "账号 2", "账号 1", null, 0, true, kitHome);
    Assert("HealthService detects auth desync & stale locks",
        hRep.IssueCount >= 1 && hRep.Items.Any(i => i.Id == "stale_locks" && i.Severity == HealthSeverity.Warning));

    var sessFile = Path.Combine(kitHome, "sessions", "rollout-metrics.jsonl");
    var sessCache = Path.Combine(kitHome, "sess-cache.json");
    var sessLines = string.Join("\n", new[]
    {
        "{\"timestamp\":\"2026-12-30T10:00:00.000Z\",\"type\":\"session_meta\",\"payload\":{\"id\":\"sess-001\",\"cwd\":\"C:\\\\dev\\\\demo-proj\",\"creator_user_id\":\"u1\",\"creator_account_id\":\"a1\",\"originator\":\"Codex Desktop\"}}",
        "{\"timestamp\":\"2026-12-30T10:00:00.500Z\",\"type\":\"turn_context\",\"payload\":{\"model\":\"gpt-5.4\"}}",
        "{\"timestamp\":\"2026-12-30T10:00:01.000Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\"}}",
        "{\"timestamp\":\"2026-12-30T10:00:01.100Z\",\"type\":\"response_item\",\"payload\":{\"type\":\"message\",\"role\":\"user\",\"content\":[{\"type\":\"input_text\",\"text\":\"帮我部署服务并检查浏览器\"}]}}",
        "{\"timestamp\":\"2026-12-30T10:00:03.000Z\",\"type\":\"response_item\",\"payload\":{\"type\":\"function_call\",\"name\":\"js\",\"namespace\":\"mcp__cua_repl\",\"arguments\":\"/skills/docker-remote-deploy/SKILL.md\"}}",
        "{\"timestamp\":\"2026-12-30T10:00:11.000Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":100000,\"cached_input_tokens\":80000,\"output_tokens\":2000,\"total_tokens\":102000}}}}",
        "{\"timestamp\":\"2026-12-30T10:00:12.000Z\",\"type\":\"response_item\",\"payload\":{\"type\":\"message\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"已完成部署与检查。\"}]}}",
        "{\"timestamp\":\"2026-12-30T10:00:13.000Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_complete\",\"last_agent_message\":\"已完成部署与检查。\"}}"
    }) + "\n";
    File.WriteAllText(sessFile, sessLines);
    var sessionsOut = SessionHistoryService.LoadSessions(90, 50, DateTimeOffset.Now, codexHome: kitHome, cachePath: sessCache);
    Assert("SessionHistory parses response time, speed, duration, skill & MCP",
        sessionsOut.Count == 1
        && sessionsOut[0].Title.Contains("帮我部署服务")
        && sessionsOut[0].ProjectName == "demo-proj"
        && Math.Abs((sessionsOut[0].AvgFirstResponseSeconds ?? 0) - 2.0) < 0.2
        && Math.Abs(sessionsOut[0].ActiveDurationSeconds - 12.0) < 0.2
        && (sessionsOut[0].OutputTokensPerSecond ?? 0) > 100
        && sessionsOut[0].Skills.GetValueOrDefault("docker-remote-deploy") == 1
        && sessionsOut[0].McpServers.GetValueOrDefault("cua_repl") == 1);
    var trMsgs = SessionHistoryService.LoadTranscript(sessFile);
    var mdOut = SessionHistoryService.BuildMarkdownReport(sessionsOut[0], "账号 1", trMsgs);
    Assert("SessionHistory exports Markdown with skills, MCP & speed",
        trMsgs.Count == 2 && mdOut.Contains("docker-remote-deploy") && mdOut.Contains("cua_repl") && mdOut.Contains("tok/s"));

    // 14. SkinStoreService: 6 built-in + 8 downloadable packs, save/load/resolve/uninstall
    var skinDir = Path.Combine(tmpDir, "skins-test");
    Assert("SkinStoreService exposes 6 built-in + 8 downloadable skins",
        SkinStoreService.BuiltInSkins.Count == 6 && SkinStoreService.BundledStoreCatalog.Count == 8);
    var sakuraPack = SkinStoreService.BundledStoreCatalog.First(x => x.Id == "sakura-breeze");
    SkinStoreService.SaveInstalledSkin(sakuraPack, skinDir);
    var customLoaded = SkinStoreService.LoadInstalledCustomSkins(skinDir);
    Assert("SkinStoreService saves and reloads installed skin pack", customLoaded.Count == 1 && customLoaded[0].Id == "sakura-breeze");
    Assert("SkinStoreService resolves active installed skin", SkinStoreService.ResolveActiveSkin("sakura-breeze", skinDir).Name == "樱花物语");
    SkinStoreService.UninstallSkin("sakura-breeze", skinDir);
    Assert("SkinStoreService uninstalls custom skin cleanly", SkinStoreService.LoadInstalledCustomSkins(skinDir).Count == 0);

    // 15. CodexThemeService: official config.toml [desktop] patching, readback, codex-theme-v1 round-trip & reset
    var codexThemeHome = Path.Combine(tmpDir, "codex-theme-home");
    Directory.CreateDirectory(codexThemeHome);
    File.WriteAllText(Path.Combine(codexThemeHome, "config.toml"), "model = \"gpt-6.3-astra\"\n\n[desktop]\nlocaleOverride = \"zh-CN\"\n\n[tui]\nscreen_reader_detection_done = true\n");
    var cyberPack = CodexThemeService.BundledStorePacks.First(x => x.Id == "codex-cyberpunk");
    CodexThemeService.ApplyToCodexDesktop(cyberPack, codexThemeHome);
    var rb = CodexThemeService.ReadCurrentDesktopTheme(codexThemeHome, CodexThemeService.BuiltInPacks.Append(cyberPack).ToList());
    Assert("CodexThemeService applies & reads back dark desktop theme", rb.AppearanceTheme == "dark" && rb.CodeThemeId == "dracula" && rb.MatchedPackId == "codex-cyberpunk");
    var rawPatched = File.ReadAllText(Path.Combine(codexThemeHome, "config.toml"));
    Assert("CodexThemeService preserves unrelated [desktop] & [tui] keys", rawPatched.Contains("localeOverride = \"zh-CN\"") && rawPatched.Contains("screen_reader_detection_done = true"));
    Assert("CodexThemeService writes Zod-required fonts.code/ui & disables high contrast", rawPatched.Contains("code = \"\"") && rawPatched.Contains("ui = \"\"") && rawPatched.Contains("accessibilityHighContrast = false"));
    var parsedV1 = CodexThemeService.ParseCodexThemeV1String(cyberPack.CodexThemeV1String, "测试赛博");
    Assert("CodexThemeService codex-theme-v1 round-trip matches", parsedV1 is not null && parsedV1.Accent == cyberPack.Accent && parsedV1.Surface == cyberPack.Surface && parsedV1.CodeThemeId == "dracula");
    CodexThemeService.ResetCodexDesktopToDefault(codexThemeHome);
    var rawReset = File.ReadAllText(Path.Combine(codexThemeHome, "config.toml"));
    Assert("CodexThemeService resets to official system default", !rawReset.Contains("[desktop.appearanceDarkChromeTheme]") && rawReset.Contains("appearanceTheme = \"system\""));

    // 16. Real-time local 100% exhaustion signal detection & non-busy detection for completed/limited sessions
    var exDir = Path.Combine(tmpDir, "exhaust-detect");
    Directory.CreateDirectory(exDir);
    var nowIsoStr = DateTimeOffset.UtcNow.ToString("O");
    var exFile = Path.Combine(exDir, "rollout-hit-limit.jsonl");
    File.WriteAllText(exFile, string.Join("\n", new[]
    {
        $"{{\"timestamp\":\"{nowIsoStr}\",\"type\":\"session_meta\",\"payload\":{{\"creator_user_id\":\"u-hit\",\"creator_account_id\":\"a-hit\",\"originator\":\"Codex Desktop\"}}}}",
        $"{{\"timestamp\":\"{nowIsoStr}\",\"type\":\"event_msg\",\"payload\":{{\"type\":\"token_count\",\"rate_limits\":{{\"limit_id\":\"codex\",\"primary\":{{\"used_percent\":100.0,\"window_minutes\":10080}}}}}}}}",
        $"{{\"timestamp\":\"{nowIsoStr}\",\"type\":\"event_msg\",\"payload\":{{\"type\":\"task_complete\",\"error\":{{\"message\":\"You've hit your usage limit.\"}}}}}}"
    }) + "\n");
    var sig = SeamlessSwitchEngine.DetectRecentExhaustionSignal(180, DateTimeOffset.UtcNow, new[] { exDir });
    Assert("DetectRecentExhaustionSignal catches local 100% usage limit & accountKey",
        sig is not null && sig.AccountKey == "u-hit::a-hit" && sig.HitPrimary);
    Assert("IsAnySessionBusy does not block on completed/rate-limited session",
        !SeamlessSwitchEngine.IsAnySessionBusy(45, DateTimeOffset.UtcNow, new[] { exDir }));

    var busyDir = Path.Combine(tmpDir, "active-busy");
    Directory.CreateDirectory(busyDir);
    File.WriteAllText(Path.Combine(busyDir, "rollout-busy.jsonl"),
        $"{{\"timestamp\":\"{nowIsoStr}\",\"type\":\"response_item\",\"payload\":{{\"type\":\"custom_tool_call\",\"name\":\"exec\"}}}}\n");
    Assert("IsAnySessionBusy still detects actively running tool session",
        SeamlessSwitchEngine.IsAnySessionBusy(45, DateTimeOffset.UtcNow, new[] { busyDir }));

    // 17. Cross-account resumed old thread must resolve active running account via rate_limits fingerprint, NOT stale Line-0 creator!
    var crossDir = Path.Combine(tmpDir, "cross-resume");
    Directory.CreateDirectory(crossDir);
    var crossAuth = Path.Combine(crossDir, "auth.json");
    File.WriteAllText(crossAuth, "{}");
    File.SetLastWriteTimeUtc(crossAuth, DateTime.UtcNow.AddMinutes(-2));
    var oldCreated = DateTimeOffset.UtcNow.AddDays(-10).ToString("O");
    double wk1 = DateTimeOffset.UtcNow.AddDays(6).ToUnixTimeSeconds();
    double wk2 = DateTimeOffset.UtcNow.AddDays(5).ToUnixTimeSeconds();
    double h5_1 = DateTimeOffset.UtcNow.AddHours(1).ToUnixTimeSeconds();
    var accPlus1 = new AccountInfo(1, "u1::a1", "account1", "p1@x.invalid", "plus", true, 56, h5_1, 9, wk1);
    var accPro2 = new AccountInfo(2, "u2::a2", "account2", "p2@x.invalid", "prolite", false, null, null, 100, wk2);
    File.WriteAllText(Path.Combine(crossDir, "rollout-old-resumed.jsonl"), string.Join("\n", new[]
    {
        $"{{\"timestamp\":\"{oldCreated}\",\"type\":\"session_meta\",\"payload\":{{\"creator_user_id\":\"u2\",\"creator_account_id\":\"a2\",\"originator\":\"Codex Desktop\"}}}}",
        $"{{\"timestamp\":\"{nowIsoStr}\",\"type\":\"event_msg\",\"payload\":{{\"type\":\"token_count\",\"rate_limits\":{{\"limit_id\":\"codex\",\"primary\":{{\"used_percent\":56.0,\"window_minutes\":300,\"resets_at\":{(long)h5_1}}},\"secondary\":{{\"used_percent\":9.0,\"window_minutes\":10080,\"resets_at\":{(long)wk1}}}}}}}}}"
    }) + "\n");
    var liveResolved = QuotaHistoryService.DetectLiveDesktopAccountKey(DateTimeOffset.UtcNow, crossAuth, new[] { crossDir }, accounts: new[] { accPlus1, accPro2 });
    Assert("DetectLiveDesktopAccountKey resolves resumed old thread to real active account u1::a1", liveResolved == "u1::a1");
    var reassigned = QuotaHistoryService.ResolveSampleAccountKey("u2::a2", true, h5_1, wk1, new[] { accPlus1, accPro2 });
    Assert("ResolveSampleAccountKey reassigns resumed sample from u2::a2 to u1::a1", reassigned == "u1::a1");
}
finally
{
    try { Directory.Delete(tmpDir, recursive: true); } catch { }
}

Console.WriteLine(failed == 0 ? "ALL WINDOWS UNIT TESTS PASSED" : $"FAILED: {failed}");
return failed == 0 ? 0 : 1;
