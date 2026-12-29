/// Which `DeckSettings` fields the phone's Mac Settings screen covers (the Mac's
/// `RemoteSettingsCatalog`) and which stay on the Mac on purpose. A test checks that every stored
/// field is in one of the two lists, so a new setting has to be put on the phone or named here.
public enum RemoteSettingsCoverage {
    /// Fields the catalog shows (changeable, or read-only where the Mac says so).
    public static let phoneFields: Set<String> = [
        "resumeOnLaunch", "compactOnResume", "continueAllOnResume", "continueMessage", "keepRemoteControlOff",
        "continueAfterUsageLimit", "compactThresholdTokens", "liveCompactTokens", "notifications", "bounceDock",
        "theme", "confirmQuit", "hideDockWhenClosed", "iCloudSync", "pencilMCP", "openFilesInBuiltInEditor",
        "editorFontSize", "editorWrapLines", "openFilesInSeparateWindow", "remoteHost", "remoteLAN", "remoteClient",
        "agentAPIEnabled", "agentAPIPort", "sessionCLIEnabled", "sessionsMayTypeIntoClaude", "sessionsMayStartSessions",
        "sessionsMayBypassPermissions", "sessionsMayUseServerPlan", "approvalWait", "sessionsMayUseSimulators",
        "simulatorsShutDownOnRelease", "simulatorsIdleShutdownMinutes", "simulatorsSlim", "antigravityEnabled",
        "codexEnabled", "stallWatch", "sessionsMayCloseSessions", "removeClosedSessions",
        "sessionsMayRestartProjectTerminals", "tellStarterOnClose", "autoResumeOnDelivery", "maxStartedSessions",
        "startedSessionsTurnGoesToStarter", "terminalProgramStatus", "simulators", "serverPlanURL",
        "serverPlanProjectRows", "serverPlanBalanceAlert", "serverPlanContainerAlerts", "keepSessionsRunning",
        "newSessionAccount", "accountSwitchMode", "accountNearLimitPercent", "accountReserve", "load", "agents",
    ]

    /// Fields deliberately not changeable from the phone.
    public static let macOnlyFields: Set<String> = [
        "remoteAddresses", // the phone keeps its own address order
        "agentRegistrations", // approved or rejected from the phone's pending agents, not a setting
        "accounts", "accountOrder", // logins happen in a terminal on the Mac (the order is shown and movable)
        "terminalFontSize", // ⌘+ / ⌘- in the Mac's terminals
        "compactThresholdKB", // superseded by compactThresholdTokens
        "continueAfterResume", "continueOnlyIfBusy", // superseded by continueAllOnResume
        "retireSessionHelper", // internal
    ]
}
