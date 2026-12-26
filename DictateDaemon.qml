import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Common
import qs.Services
import qs.Widgets
import qs.Modules.Plugins

// Background part of the plugin: owns the recorder and answers
// `dms ipc call dictate <toggle|start|stop|cancel|status>`.
PluginComponent {
    id: root

    readonly property string scriptPath: decodeURIComponent(Qt.resolvedUrl("dictate.sh").toString().replace(/^file:\/\//, ""))

    // idle | recording | transcribing
    property string status: "idle"
    property string lastText: ""

    readonly property int maxSeconds: parseInt(pluginData.maxSeconds ?? 120) || 120

    // True while the current recording is typed phrase by phrase.
    property bool live: false
    // Goes up with every recording, so a late reply from an old one is ignored.
    property int session: 0

    // Seconds recorded so far, shown in the on-screen indicator.
    property int elapsed: 0

    function env() {
        const d = pluginData;
        const e = {
            "DICTATE_BACKEND": d.backend || "whisper-cpp",
            "DICTATE_MODEL": d.model || "base.en",
            "DICTATE_LANGUAGE": d.language || "auto",
            "DICTATE_WORDS": d.customWords || "",
            "DICTATE_TYPER": d.typer || "wtype",
            "DICTATE_COPY": d.copyToClipboard ? "1" : "0",
            "DICTATE_API_URL": d.apiUrl || "https://api.groq.com/openai/v1",
            "DICTATE_API_MODEL": d.apiModel || "whisper-large-v3-turbo"
        };
        if (d.apiKey)
            e["DICTATE_API_KEY"] = d.apiKey;
        if (d.whisperBin)
            e["DICTATE_WHISPER_BIN"] = d.whisperBin;
        return e;
    }

    function setState(s) {
        status = s;
        PluginService.setGlobalVar(pluginId || "dictate", "state", s);
    }

    function run(action, onDone) {
        const p = scriptProcess.createObject(root, {
            "command": ["bash", root.scriptPath, action],
            "environment": root.env(),
            "onDone": onDone
        });
        p.running = true;
    }

    function start() {
        if (status !== "idle")
            return status;
        overlay.screen = CompositorService.getFocusedScreen?.() ?? Quickshell.screens[0];
        elapsed = 0;
        live = pluginData.liveTyping === true;
        const id = ++session;
        setState("recording");
        run("start", (out, err, code) => {
            if (code !== 0) {
                setState("idle");
                ToastService.showError("Dictate: could not start recording", err);
            } else if (live && id === session) {
                run("live", (out, err, code) => {
                    if (id === session)
                        finished(out, err, code);
                });
            }
        });
        return "recording";
    }

    function stop() {
        if (status !== "recording")
            return status;
        setState("transcribing");
        // In live mode the running "live" process types the rest and reports back.
        run(live ? "finish" : "stop", live ? null : finished);
        return "transcribing";
    }

    function finished(out, err, code) {
        setState("idle");
        if (code !== 0) {
            ToastService.showError("Dictate: transcription failed", err);
            return;
        }
        root.lastText = out.trim();
        PluginService.setGlobalVar(pluginId || "dictate", "lastText", root.lastText);
        if (!root.lastText && pluginData.notifyEmpty !== false)
            ToastService.showInfo("Dictate: no speech heard");
    }

    function toggle() {
        if (status === "idle")
            return start();
        if (status === "recording")
            return stop();
        return status;
    }

    function cancel() {
        if (status !== "recording")
            return status;
        session++;
        run("cancel", () => setState("idle"));
        return "cancelled";
    }

    Timer {
        id: limitTimer
        interval: root.maxSeconds * 1000
        running: root.status === "recording"
        onTriggered: root.stop()
    }

    Timer {
        interval: 1000
        repeat: true
        running: root.status === "recording"
        onTriggered: root.elapsed++
    }

    // On-screen indicator. A plain layer-shell window rather than DMS's own OSD, whose
    // internals differ between versions. It never takes focus or clicks, so the text
    // still goes to the window you were typing in. Kept in this file because DMS needs
    // a restart to see files added by a plugin update.
    PanelWindow {
        id: overlay

        readonly property bool recording: root.status === "recording"

        visible: root.status !== "idle" && root.pluginData.showIndicator !== false
        color: "transparent"
        implicitWidth: pill.width
        implicitHeight: pill.height
        exclusiveZone: 0
        mask: Region {}

        anchors.bottom: true
        margins.bottom: 96 // clear of DMS's volume and brightness displays

        WlrLayershell.namespace: "dms:dictate"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

        Rectangle {
            id: pill
            width: pillRow.implicitWidth + Theme.spacingL * 2
            height: 48
            radius: height / 2
            color: Theme.surfaceContainer
            border.width: 1
            border.color: overlay.recording ? Theme.error : Theme.primary

            Row {
                id: pillRow
                anchors.centerIn: parent
                spacing: Theme.spacingM

                DankIcon {
                    id: pillIcon
                    anchors.verticalCenter: parent.verticalCenter
                    name: overlay.recording ? "mic" : "progress_activity"
                    size: 24
                    color: overlay.recording ? Theme.error : Theme.primary

                    SequentialAnimation on opacity {
                        running: overlay.visible && overlay.recording
                        loops: Animation.Infinite
                        onStopped: pillIcon.opacity = 1
                        NumberAnimation {
                            to: 0.35
                            duration: 700
                        }
                        NumberAnimation {
                            to: 1
                            duration: 700
                        }
                    }

                    RotationAnimation on rotation {
                        running: overlay.visible && !overlay.recording
                        from: 0
                        to: 360
                        duration: 1000
                        loops: Animation.Infinite
                        onStopped: pillIcon.rotation = 0
                    }
                }

                StyledText {
                    anchors.verticalCenter: parent.verticalCenter
                    text: overlay.recording ? "Listening…" : "Transcribing…"
                    font.pixelSize: Theme.fontSizeMedium
                    color: Theme.surfaceText
                }

                StyledText {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: overlay.recording
                    text: Math.floor(root.elapsed / 60) + ":" + String(root.elapsed % 60).padStart(2, "0")
                    font.pixelSize: Theme.fontSizeMedium
                    color: Theme.surfaceVariantText
                }
            }
        }
    }

    Component {
        id: scriptProcess

        // Calls onDone once stdout, stderr and the exit code are all in,
        // since Quickshell does not promise which of them arrives last.
        Process {
            id: proc

            property var onDone: null
            property string out: ""
            property string err: ""
            property int code: -1
            property int pending: 3

            function settle() {
                if (--pending > 0)
                    return;
                if (onDone)
                    onDone(out, err.trim(), code);
                destroy();
            }

            stdout: StdioCollector {
                onStreamFinished: {
                    proc.out = text;
                    proc.settle();
                }
            }
            stderr: StdioCollector {
                onStreamFinished: {
                    proc.err = text;
                    proc.settle();
                }
            }

            onExited: exitCode => {
                code = exitCode;
                settle();
            }
        }
    }

    IpcHandler {
        target: "dictate"

        function toggle(): string {
            return root.toggle();
        }
        function start(): string {
            return root.start();
        }
        function stop(): string {
            return root.stop();
        }
        function cancel(): string {
            return root.cancel();
        }
        function status(): string {
            return root.status;
        }
        function last(): string {
            return root.lastText;
        }
    }

    Component.onCompleted: {
        // Clear a recorder left over from a previous shell session.
        run("cancel", () => setState("idle"));
    }
}
