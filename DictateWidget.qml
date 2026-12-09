import QtQuick
import Quickshell
import qs.Common
import qs.Services
import qs.Widgets
import qs.Modules.Plugins

// Bar pill: shows whether dictation is idle, recording or transcribing.
// Left click toggles recording, right click cancels.
// Uses only the classic horizontalBarPill/verticalBarPill API so it loads on DMS 1.5 and newer.
PluginComponent {
    id: root

    PluginGlobalVar {
        id: dictState
        varName: "state"
        defaultValue: "idle"
    }

    readonly property bool recording: dictState.value === "recording"
    readonly property bool transcribing: dictState.value === "transcribing"
    readonly property string iconName: recording ? "mic" : transcribing ? "progress_activity" : "mic_none"
    readonly property color iconColor: recording ? Theme.error : Theme.widgetIconColor

    pillClickAction: () => Quickshell.execDetached(["dms", "ipc", "call", "dictate", "toggle"])
    pillRightClickAction: () => Quickshell.execDetached(["dms", "ipc", "call", "dictate", "cancel"])

    component StatusIcon: DankIcon {
        id: icon
        name: root.iconName
        size: root.iconSize
        color: root.iconColor

        RotationAnimation on rotation {
            running: root.transcribing
            from: 0
            to: 360
            duration: 1000
            loops: Animation.Infinite
            onStopped: icon.rotation = 0
        }
    }

    horizontalBarPill: Component {
        StatusIcon {}
    }

    verticalBarPill: Component {
        StatusIcon {}
    }

    ccWidgetIcon: recording ? "mic" : "mic_none"
    ccWidgetPrimaryText: "Dictate"
    ccWidgetSecondaryText: recording ? "Listening…" : transcribing ? "Transcribing…" : "Press to talk"
    ccWidgetIsActive: recording
    onCcWidgetToggled: Quickshell.execDetached(["dms", "ipc", "call", "dictate", "toggle"])
}
