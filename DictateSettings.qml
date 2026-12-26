import QtQuick
import Quickshell.Io
import qs.Common
import qs.Widgets
import qs.Modules.Plugins

PluginSettings {
    id: root
    pluginId: "dictate"

    readonly property string scriptPath: decodeURIComponent(Qt.resolvedUrl("dictate.sh").toString().replace(/^file:\/\//, ""))
    property string bindStatus: ""
    property bool bindError: false

    function refreshBindStatus() {
        const applied = loadValue("appliedShortcut", "");
        bindStatus = applied ? "Active shortcut: " + applied : "No shortcut set yet.";
    }

    Component.onCompleted: refreshBindStatus()
    onPluginServiceChanged: refreshBindStatus()

    // A plain button, so it looks the same on every DMS version.
    component ActionButton: Rectangle {
        id: btn
        property string label: ""
        property bool primary: false
        signal activated

        width: btnText.implicitWidth + Theme.spacingM * 2
        height: 36
        radius: Theme.cornerRadius
        color: primary ? Theme.primary : Theme.surfaceContainerHigh
        opacity: mouse.containsMouse ? 0.85 : 1
        activeFocusOnTab: true

        StyledText {
            id: btnText
            anchors.centerIn: parent
            text: btn.label
            font.pixelSize: Theme.fontSizeMedium
            color: btn.primary ? Theme.primaryText : Theme.surfaceText
        }

        MouseArea {
            id: mouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: {
                // Take focus first so the shortcut field commits what was typed.
                btn.forceActiveFocus();
                Qt.callLater(btn.activated);
            }
        }
    }

    function runBind(args, onOk) {
        bindProc.onOk = onOk;
        bindProc.err = "";
        bindProc.pending = 2;
        bindProc.command = ["bash", root.scriptPath].concat(args);
        bindProc.running = true;
    }

    function applyShortcut() {
        const key = (shortcutSetting.value || "").trim();
        if (!key) {
            bindError = true;
            bindStatus = "Type a shortcut first, for example Mod+Shift+D.";
            return;
        }
        const old = loadValue("appliedShortcut", "");
        runBind(["bind", key, old], () => saveValue("appliedShortcut", key));
    }

    function removeShortcut() {
        const old = loadValue("appliedShortcut", "");
        if (!old) {
            bindError = false;
            bindStatus = "No shortcut set yet.";
            return;
        }
        runBind(["unbind", old], () => saveValue("appliedShortcut", ""));
    }

    Process {
        id: bindProc
        property var onOk: null
        property string err: ""
        property int code: -1
        property int pending: 0

        function settle() {
            if (--pending > 0)
                return;
            // Exit 3: bind saved, but niri doesn't include DMS's binds file yet.
            if ((code === 0 || code === 3) && onOk)
                onOk();
            root.bindError = code !== 0;
            if (code === 0)
                root.refreshBindStatus();
            else
                root.bindStatus = err.replace(/^dictate: /, "") || "Something went wrong (exit code " + code + ").";
        }

        stderr: StdioCollector {
            onStreamFinished: {
                bindProc.err = text.trim();
                bindProc.settle();
            }
        }

        onExited: exitCode => {
            code = exitCode;
            settle();
        }
    }

    StringSetting {
        id: shortcutSetting
        settingKey: "shortcut"
        label: "Keyboard shortcut"
        description: "Press it once to start talking and again to type the text. Uses niri key names, e.g. Mod+Shift+D, Mod+Alt+V, Ctrl+Alt+Space. Saved through DMS's keybinds, so it also shows up in Settings → Keybinds."
        placeholder: "Mod+Shift+D"
        defaultValue: "Mod+Shift+D"
    }

    Row {
        spacing: Theme.spacingS

        ActionButton {
            label: "Apply shortcut"
            primary: true
            onActivated: root.applyShortcut()
        }

        ActionButton {
            label: "Remove shortcut"
            onActivated: root.removeShortcut()
        }
    }

    StyledText {
        width: parent.width
        text: root.bindStatus
        wrapMode: Text.WordWrap
        font.pixelSize: Theme.fontSizeSmall
        color: root.bindError ? Theme.error : Theme.surfaceVariantText
    }

    ToggleSetting {
        settingKey: "liveTyping"
        label: "Type while I speak"
        description: "Types each phrase when you pause, instead of everything at the end. Uses more CPU, and the text goes to whichever window is focused. Needs python3."
        defaultValue: false
    }

    ToggleSetting {
        settingKey: "showIndicator"
        label: "On-screen indicator"
        description: "Shows Listening and Transcribing at the bottom of the screen while you dictate."
        defaultValue: true
    }

    SelectionSetting {
        settingKey: "backend"
        label: "Transcription"
        description: "Local backends keep your voice on this computer. The cloud option sends audio to an OpenAI-compatible API."
        options: [
            {
                label: "whisper.cpp (local)",
                value: "whisper-cpp"
            },
            {
                label: "faster-whisper (local)",
                value: "faster-whisper"
            },
            {
                label: "Cloud API (Groq, OpenAI…)",
                value: "openai"
            }
        ]
        defaultValue: "whisper-cpp"
    }

    StringSetting {
        settingKey: "model"
        label: "Local model"
        description: "Model name such as tiny.en, base.en, small or large-v3-turbo, or a full path to a ggml .bin file. Download one with: dictate.sh download-model base.en"
        placeholder: "base.en"
        defaultValue: "base.en"
    }

    StringSetting {
        settingKey: "language"
        label: "Language"
        description: "auto to detect, or a code like en, hi, de. Models ending in .en only understand English."
        placeholder: "auto"
        defaultValue: "auto"
    }

    StringSetting {
        settingKey: "customWords"
        label: "Custom words"
        description: "Names and terms to spell correctly, separated by commas. If one still comes out wrong, write wrong=Right to always correct it, e.g. superbase=Supabase. Keep the list short: the model only reads about 200 tokens of it."
        placeholder: "niri, Next.js, superbase=Supabase"
        defaultValue: ""
    }

    SelectionSetting {
        settingKey: "typer"
        label: "How to insert the text"
        options: [
            {
                label: "Type it (wtype)",
                value: "wtype"
            },
            {
                label: "Type it (ydotool)",
                value: "ydotool"
            },
            {
                label: "Paste from clipboard (Ctrl+V)",
                value: "clipboard"
            },
            {
                label: "Clipboard only, don't type",
                value: "none"
            }
        ]
        defaultValue: "wtype"
    }

    ToggleSetting {
        settingKey: "copyToClipboard"
        label: "Also copy to clipboard"
        defaultValue: false
    }

    SliderSetting {
        settingKey: "maxSeconds"
        label: "Stop recording after"
        defaultValue: 120
        minimum: 10
        maximum: 600
        unit: "s"
    }

    StringSetting {
        settingKey: "apiUrl"
        label: "Cloud API URL"
        description: "Only used by the cloud option. Groq: https://api.groq.com/openai/v1 · OpenAI: https://api.openai.com/v1"
        placeholder: "https://api.groq.com/openai/v1"
        defaultValue: "https://api.groq.com/openai/v1"
    }

    StringSetting {
        settingKey: "apiModel"
        label: "Cloud model"
        placeholder: "whisper-large-v3-turbo"
        defaultValue: "whisper-large-v3-turbo"
    }

    StringSetting {
        settingKey: "apiKey"
        label: "Cloud API key"
        description: "Stored in plain text in your DMS settings. To keep it out of there, leave this empty and set DICTATE_API_KEY in your session environment instead."
        placeholder: "sk-..."
        defaultValue: ""
    }
}
