import QtQuick
import Quickshell.Io
import qs.Common
import qs.Services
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
        setState("recording");
        run("start", (out, err, code) => {
            if (code !== 0) {
                setState("idle");
                ToastService.showError("Dictate: could not start recording", err);
            }
        });
        return "recording";
    }

    function stop() {
        if (status !== "recording")
            return status;
        setState("transcribing");
        run("stop", (out, err, code) => {
            setState("idle");
            if (code !== 0) {
                ToastService.showError("Dictate: transcription failed", err);
                return;
            }
            root.lastText = out.trim();
            PluginService.setGlobalVar(pluginId || "dictate", "lastText", root.lastText);
            if (!root.lastText && pluginData.notifyEmpty !== false)
                ToastService.showInfo("Dictate: no speech heard");
        });
        return "transcribing";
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
        run("cancel", () => setState("idle"));
        return "cancelled";
    }

    Timer {
        id: limitTimer
        interval: root.maxSeconds * 1000
        running: root.status === "recording"
        onTriggered: root.stop()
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
