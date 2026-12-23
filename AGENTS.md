# Codex Mobile development rules

## Native interface

- Treat Multigravity for iOS as the reference for every screen. Match its native navigation, hierarchy, typography, spacing, colors, controls, gestures, loading states, menus and light/dark appearance. Compare the corresponding Swift sources and screenshots before and after a change.
- Keep matching features in the same place and preserve the familiar interaction. Map the Codex App Server protocol to that interaction in the gateway and data models first. This applies to conversations, tools, MCP, skills, memory, scheduled tasks and settings.
- Adapt controls only where Codex capabilities actually differ. Explain the difference in the review notes. Never display fabricated metrics or working-looking buttons without an implementation. Preserve the upstream attribution when reusing MIT-licensed code.
- Use native SwiftUI/UIKit on iOS and Go for the host. Local test orchestration stays separate from runtime code.

## Verification

- Prefer the designated remote iOS simulator for development, UI interaction, screenshots and recordings. Keep local host names, signing overrides, real chat transcripts, device IDs, QR images and test artifacts out of Git. Machine-specific procedures belong in the ignored private documentation.
- Confirm project grouping, pagination, live text, streaming recovery, send, steer and interrupt using a dedicated test conversation. Check thread and turn IDs on both sides. A visible title or an HTTP success alone does not establish same-turn control.
- Preserve the user's active desktop and its approvals. Never silently grant stronger permissions to a device or retry an ambiguous write. Never steer a different turn when the original one ends.
- Run Go tests with the race detector, vet and the relevant Xcode build. Inspect simulator output before claiming UI parity or pushing a feature.
