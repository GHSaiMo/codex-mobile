package page.modex.app

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp

@Composable
fun PrivacyPolicySheet(close: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val context = LocalContext.current

    Sheet("隐私政策".loc, close) {
        ScrollBody {
            Heading("零遥测与直连加密".loc)
            Panel {
                Label(
                    "Modex 不包含任何第三方广告 SDK、行为统计追踪或开发者数据分析服务。所有对话内容、代码片段、文件预览与终端输出仅在您的 Android 设备与您手动配对的自托管 Modex 电脑网关之间传输。".loc,
                    14,
                    paint.sub,
                    modifier = Modifier.padding(16.dp),
                )
            }

            Heading("传输保护".loc)
            Panel {
                Label(
                    "局域网通信采用 TLS 1.3 与叶证书 SHA-256 指纹锁定；远程中继采用基于 P-256 ECDH、HKDF-SHA256 与 AES-256-GCM 的零知识端到端加密（E2EE），中继节点无法解密您的消息内容。".loc,
                    14,
                    paint.sub,
                    modifier = Modifier.padding(16.dp),
                )
            }

            Heading("本地存储与缓存".loc)
            Panel {
                Label(
                    "配对凭据与设备密钥通过 AndroidKeyStore AES-256-GCM 加密保存在本机应用私有目录且禁止云备份；离线会话与图片缩略图保存在本地缓存目录，您可随时在「设置 → 文件与存储」中一键清空，或随时解除设备配对。".loc,
                    14,
                    paint.sub,
                    modifier = Modifier.padding(16.dp),
                )
            }

            Heading("Android 系统权限用途".loc)
            Panel {
                val permissions =
                    listOf(
                        "网络与连接状态 (INTERNET / ACCESS_NETWORK_STATE)".loc to
                            "仅用于连接您配对的局域网网关或 E2EE 中继，以及在网络诊断页显示当前 Wi-Fi、蜂窝网络与 VPN 状态。".loc,
                        "相机 (CAMERA)".loc to
                            "仅用于扫描电脑端 Modex 网关配对二维码，以及在对话中主动拍照发送图片。".loc,
                        "照片与媒体读取 (READ_MEDIA_IMAGES / READ_EXTERNAL_STORAGE)".loc to
                            "仅用于在对话中选取本地照片发送与批注，或从相册识别配对二维码。".loc,
                        "麦克风与音频设置 (RECORD_AUDIO / MODIFY_AUDIO_SETTINGS)".loc to
                            "默认关闭；仅在您主动开启语音输入并进行语音听写或实验性实时语音对话时采集音频并经配对网关处理，绝不后台静默录音。".loc,
                        "通知与震动 (POST_NOTIFICATIONS / VIBRATE)".loc to
                            "仅用于在任务完成、等待审批、等待回答或发生异常时向本机推送提醒并提供轻触反馈。".loc,
                        "安装应用内更新 (REQUEST_INSTALL_PACKAGES)".loc to
                            "仅用于在您手动确认更新后，校验官方发布的 APK 哈希与签名证书并拉起系统安装器完成覆盖升级，绝不静默下载或安装。".loc,
                    )
                permissions.forEachIndexed { index, (title, desc) ->
                    if (index > 0) DividerLine(16)
                    Column(
                        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Label(title, 14, paint.ink, bold = true)
                        Label(desc, 13, paint.sub)
                    }
                }
            }

            Panel {
                Line(
                    "在 GitHub 审查完整开源代码".loc,
                    icon = Icons.AutoMirrored.Rounded.OpenInNew,
                    tint = paint.accent,
                    end = { Glyph(Icons.AutoMirrored.Rounded.OpenInNew, paint.sub, 16) },
                ) {
                    context.openSite("https://github.com/GHSaiMo/codex-mobile")
                }
            }
        }
    }
}

private data class LicenseNoticeItem(
    val id: String,
    val name: String,
    val license: String,
    val summary: String,
    val fullText: String,
)

@Composable
fun OpenSourceLicensesSheet(close: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val context = LocalContext.current

    fun readAssetOrFallback(filename: String, fallback: String): String =
        runCatching { context.assets.open(filename).bufferedReader().use { it.readText() } }
            .getOrDefault(fallback)

    val notices =
        remember(activeLang) {
            val modexLicense = readAssetOrFallback("LICENSE.txt", MIT_MODEX_TEXT)
            val mgyLicense = readAssetOrFallback("Multigravity-LICENSE.txt", MIT_MGY_TEXT)
            val apacheLicense = readAssetOrFallback("Apache-2.0.txt", APACHE_SUMMARY_TEXT)
            listOf(
                LicenseNoticeItem(
                    id = "modex",
                    name = "Modex (Codex Mobile)",
                    license = "MIT License",
                    summary = "Copyright (c) 2026 Codex Mobile Contributors",
                    fullText = modexLicense,
                ),
                LicenseNoticeItem(
                    id = "multigravity",
                    name = "Multigravity (antigravity-mobile)",
                    license = "MIT License",
                    summary =
                        "Copyright (c) 2026 Antigravity Mobile Contributors — 分组设置、配对主机管理、Markdown 渲染引擎、长图/报告导出与工具看板组件改编自 Multigravity。".loc,
                    fullText = mgyLicense,
                ),
                LicenseNoticeItem(
                    id = "katex",
                    name = "KaTeX",
                    license = "MIT License",
                    summary = "Copyright (c) 2013-2026 Khan Academy — 离线数学公式排版渲染引擎。".loc,
                    fullText = MIT_KATEX_TEXT,
                ),
                LicenseNoticeItem(
                    id = "mermaid",
                    name = "Mermaid",
                    license = "MIT License",
                    summary = "Copyright (c) 2014-2026 Knut Sveidqvist — 离线流程图与架构图渲染引擎。".loc,
                    fullText = MIT_MERMAID_TEXT,
                ),
                LicenseNoticeItem(
                    id = "go-toml",
                    name = "github.com/pelletier/go-toml/v2",
                    license = "MIT License",
                    summary = "Copyright (c) 2021 - 2023 Thomas Pelletier — 桌面端网关 TOML 配置解析依赖。".loc,
                    fullText = MIT_GO_TOML_TEXT,
                ),
                LicenseNoticeItem(
                    id = "gorilla-websocket",
                    name = "github.com/gorilla/websocket",
                    license = "BSD-2-Clause",
                    summary = "Copyright (c) 2013 The Gorilla WebSocket Authors — 桌面端网关 WebSocket 通信依赖。".loc,
                    fullText = BSD2_GORILLA_TEXT,
                ),
                LicenseNoticeItem(
                    id = "go-qrcode",
                    name = "github.com/skip2/go-qrcode",
                    license = "MIT License",
                    summary = "Copyright (c) 2014 Tom Harwood — 桌面端配对二维码生成依赖。".loc,
                    fullText = MIT_GO_QRCODE_TEXT,
                ),
                LicenseNoticeItem(
                    id = "golang-x",
                    name = "golang.org/x/net & golang.org/x/sys",
                    license = "BSD-3-Clause",
                    summary = "Copyright 2009 The Go Authors — 桌面端网关网络与系统调用依赖。".loc,
                    fullText = BSD3_GOLANG_X_TEXT,
                ),
                LicenseNoticeItem(
                    id = "android-apache",
                    name = "AndroidX, Jetpack Compose, OkHttp, Kotlinx, ZXing & Coil",
                    license = "Apache-2.0",
                    summary = "Android 移动端基础组件、网络库、二维码识别与图像加载依赖。".loc,
                    fullText = apacheLicense,
                ),
            )
        }

    var expandedIds by remember { mutableStateOf(emptySet<String>()) }

    Sheet("开源许可".loc, close) {
        ScrollBody {
            Foot("Modex 使用 Multigravity 的原生交互与部分界面实现，并遵循以下开源组件许可协议。".loc)
            notices.forEach { item ->
                val expanded = item.id in expandedIds
                Panel {
                    Column(
                        Modifier.fillMaxWidth()
                            .clickable {
                                expandedIds =
                                    if (expanded) expandedIds - item.id else expandedIds + item.id
                            }
                            .padding(horizontal = 16.dp, vertical = 12.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Row(
                            Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Label(item.name, 15, bold = true, modifier = Modifier.weight(1f))
                            Box(
                                Modifier.clip(CircleShape)
                                    .background(paint.sub.copy(alpha = 0.12f))
                                    .padding(horizontal = 8.dp, vertical = 3.dp)
                            ) {
                                Label(item.license, 11, paint.sub, bold = true, lines = 1)
                            }
                            Glyph(
                                if (expanded) RI.ExpandLess else RI.ExpandMore,
                                paint.muted,
                                18,
                            )
                        }
                        Label(item.summary, 12, paint.sub)
                        if (expanded) {
                            DividerLine()
                            SelectionContainer {
                                Label(
                                    item.fullText,
                                    11,
                                    paint.sub,
                                    mono = true,
                                    modifier = Modifier.padding(top = 6.dp),
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

private const val MIT_MODEX_TEXT =
    """MIT License

Copyright (c) 2026 Codex Mobile Contributors

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED."""

private const val MIT_MGY_TEXT =
    """MIT License

Copyright (c) 2026 Antigravity Mobile Contributors

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED."""

private const val MIT_KATEX_TEXT =
    """The MIT License (MIT)

Copyright (c) 2013-2026 Khan Academy and other contributors

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED."""

private const val MIT_MERMAID_TEXT =
    """The MIT License (MIT)

Copyright (c) 2014 - 2026 Knut Sveidqvist

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED."""

private const val MIT_GO_TOML_TEXT =
    """The MIT License (MIT)

Copyright (c) 2021 - 2023 Thomas Pelletier

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED."""

private const val BSD2_GORILLA_TEXT =
    """BSD 2-Clause License

Copyright (c) 2013 The Gorilla WebSocket Authors. All rights reserved.

Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:
- Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
- Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES ARE DISCLAIMED."""

private const val MIT_GO_QRCODE_TEXT =
    """The MIT License (MIT)

Copyright (c) 2014 Tom Harwood

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED."""

private const val BSD3_GOLANG_X_TEXT =
    """BSD 3-Clause License

Copyright 2009 The Go Authors.

Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:
- Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
- Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.
- Neither the name of Google LLC nor the names of its contributors may be used to endorse or promote products derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES ARE DISCLAIMED."""

private const val APACHE_SUMMARY_TEXT =
    """Apache License, Version 2.0

Licensed under the Apache License, Version 2.0 (the "License"); you may not use these components except in compliance with the License. You may obtain a copy of the License at http://www.apache.org/licenses/LICENSE-2.0."""
