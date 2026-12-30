# Third-party notices

The SwiftUI interface, [welcome guide](ios/CodexMobile/OnboardingGuide.swift), [conversation overview](ios/CodexMobile/ConversationHub.swift), [document cards and long-image sharing](ios/CodexMobile/ConversationDocuments.swift), [Quick Look viewer](ios/CodexMobile/LinkedDocumentSheet.swift), [adaptive tables](ios/CodexMobile/Markdown/MarkdownAutoTable.swift), [input bar and expanded editor](ios/CodexMobile/Composer.swift), [text selection, Markdown copying and quote cards](ios/CodexMobile/TextSelection), [background terminal cards and task board](ios/CodexMobile/TerminalBoard.swift), [token history charts](ios/CodexMobile/TokenHistoryCharts.swift), [account history tab](ios/CodexMobile/TokenHistory.swift), [memory section](ios/CodexMobile/MemorySettings.swift), [scheduled task board](ios/CodexMobile/ScheduleBoard.swift), [plugin board](ios/CodexMobile/PluginBoard.swift), [context meter and sheet](ios/CodexMobile/ContextSheet.swift), [queue controls](ios/CodexMobile/ConversationTools.swift), [MCP server and parameter views](ios/CodexMobile/MCPInventory.swift), [skill cards and details](ios/CodexMobile/SkillDetail.swift), [command picker and chips](ios/CodexMobile/ComposerPicker.swift), [plan cards](ios/CodexMobile/StepPlanCardView.swift), [file approval previews](ios/CodexMobile/PatchApprovalSheet.swift), [workspace changes](ios/CodexMobile/WorkspaceSheet.swift), [code and file search](ios/CodexMobile/WorkspaceSearchTabView.swift), [file change cards](ios/CodexMobile/ChangesScreen.swift), [diff viewer](ios/CodexMobile/DiffViewerSheet.swift), [Markdown parsing, streaming stabilization and syntax highlighting](ios/CodexMobile/Markdown), [glass compatibility helpers](ios/CodexMobile/LiquidGlassCompat.swift) and [camera scanner](ios/CodexMobile/Scanner.swift) include work adapted from [Multigravity](https://github.com/GHSaiMo/antigravity-mobile). Its [original MIT notice](ios/Multigravity-LICENSE.txt) is included with the iOS sources.

The [grouped settings](ios/CodexMobile/MobileSettings.swift), [new conversation menu](ios/CodexMobile/NewConversationSheet.swift), [turn navigator](ios/CodexMobile/TurnOutline.swift), [favorite models](ios/CodexMobile/ModelDeck.swift), [model and effort picker](ios/CodexMobile/ModelSlidePickerOverlay.swift) and [press and slide recognizer](ios/CodexMobile/ChipLongPressSlideGesture.swift) also use or adapt Multigravity code under the same MIT license.

The same notice covers the [paired hosts list](ios/CodexMobile/PairedHostsView.swift), [host title](ios/CodexMobile/HostTitle.swift), [title gestures](ios/CodexMobile/HostTitleGestures.swift), [host picker](ios/CodexMobile/HostSlidePicker.swift), [conversation grouping](ios/CodexMobile/ConversationGrouping.swift), [project order](ios/CodexMobile/ProjectOrder.swift), [archive](ios/CodexMobile/ArchiveSheet.swift), [display settings](ios/CodexMobile/InterfaceSettings.swift), [bubble colors](ios/CodexMobile/UserBubbleStyle.swift), [account quota panel](ios/CodexMobile/QuotaSheet.swift) and [usage report and poster](ios/CodexMobile/TokenHistoryExport.swift).

The [pairing scanner](ios/CodexMobile/PairingScanner.swift), [QR photo decoder](ios/CodexMobile/QRImageDecoder.swift), [offline KaTeX math renderer and LaTeX document converter](ios/CodexMobile/Markdown/KaTeXRenderEngine.swift), and [Mermaid diagram viewer](ios/CodexMobile/Markdown/MermaidDiagramView.swift) also adapt Multigravity code under that license.

The iOS client also bundles offline copies of [KaTeX](ios/CodexMobile/Resources/katex) (including its `mhchem` extension and KaTeX web fonts) and [Mermaid](ios/CodexMobile/Resources/mermaid.min.js) under their respective MIT licenses below.

### KaTeX (and mhchem extension)

```text
The MIT License (MIT)

Copyright (c) 2013-2020 Khan Academy and other contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### Mermaid

```text
The MIT License (MIT)

Copyright (c) 2014 - 2022 Knut Sveidqvist

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Android client

The [Markdown parser and models](android/app/src/main/java/page/modex/app/markdown), [conversation swipe rules](android/app/src/main/java/page/modex/app/ConversationSwipeGesture.kt) and [in-app updater](android/app/src/main/java/page/modex/app/AppUpdateInstaller.kt) adapt source from [Multigravity for Android](https://github.com/GHSaiMo/antigravity-mobile/tree/main/android). Its host picker, conversation list, model gestures and grouped settings informed the native Compose views. The [upstream MIT license](android/app/src/main/assets/Multigravity-LICENSE.txt) is included in the Android app.

The [Android build](android/app/build.gradle.kts) uses Kotlin, kotlinx.coroutines, kotlinx.serialization, AndroidX, Jetpack Compose, Material Icons, OkHttp, Okio, ZXing and JourneyApps ZXing Android Embedded. These projects are distributed under [Apache License 2.0](android/app/src/main/assets/Apache-2.0.txt). The included Gradle wrapper uses the same license. JUnit is a test-only dependency. The Android app includes license texts under **设置 → 开源许可**.

## Host

The following licenses correspond to the Go dependencies in [host/go.mod](host/go.mod).

## github.com/pelletier/go-toml/v2

```text
The MIT License (MIT)

go-toml v2
Copyright (c) 2021 - 2023 Thomas Pelletier

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## github.com/gorilla/websocket

```text
Copyright (c) 2013 The Gorilla WebSocket Authors. All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

  Redistributions of source code must retain the above copyright notice, this
  list of conditions and the following disclaimer.

  Redistributions in binary form must reproduce the above copyright notice,
  this list of conditions and the following disclaimer in the documentation
  and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

## github.com/skip2/go-qrcode

```text
Copyright (c) 2014 Tom Harwood

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

## golang.org/x/net and golang.org/x/sys

```text
Copyright 2009 The Go Authors.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

   * Redistributions of source code must retain the above copyright
notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above
copyright notice, this list of conditions and the following disclaimer
in the documentation and/or other materials provided with the
distribution.
   * Neither the name of Google LLC nor the names of its
contributors may be used to endorse or promote products derived from
this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```
