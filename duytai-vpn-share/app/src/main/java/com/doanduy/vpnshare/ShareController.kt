package com.doanduy.vpnshare

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

object ShareController {
    data class Status(
        val version: String,
        val running: Boolean,
        val vpn: String,
        val tether: String,
        val chain: String,
        val offloadDisabled: String,
        val autostart: Boolean,
        val raw: String,
    )

    suspend fun status(): Status = withContext(Dispatchers.IO) {
        val r = RootShell.vpnshare("status", "--json")
        if (r.ok && r.out.startsWith("{")) {
            fun pick(key: String): String {
                val re = Regex("\"$key\"\\s*:\\s*(\"[^\"]*\"|true|false)")
                val m = re.find(r.out) ?: return ""
                return m.groupValues[1].trim('"')
            }
            Status(
                version = pick("version"),
                running = pick("running") == "true",
                vpn = pick("vpn"),
                tether = pick("tether"),
                chain = pick("chain"),
                offloadDisabled = pick("tether_offload_disabled"),
                autostart = pick("zerotouch") == "true" || pick("autostart") == "true",
                raw = r.out,
            )
        } else {
            val text = RootShell.vpnshare("status")
            Status(
                version = "?",
                running = text.out.contains("running=yes"),
                vpn = Regex("vpn=(\\S+)").find(text.out)?.groupValues?.getOrNull(1).orEmpty(),
                tether = Regex("tether=(\\S+)").find(text.out)?.groupValues?.getOrNull(1).orEmpty(),
                chain = Regex("chain=(\\S+)").find(text.out)?.groupValues?.getOrNull(1).orEmpty(),
                offloadDisabled = "?",
                autostart = text.out.contains("zerotouch=true") || text.out.contains("autostart=yes"),
                raw = text.message,
            )
        }
    }

    suspend fun start(wait: Boolean): RootShell.Result = withContext(Dispatchers.IO) {
        if (wait) RootShell.vpnshare("wait-start", "60") else RootShell.vpnshare("start")
    }

    suspend fun stop(): RootShell.Result = withContext(Dispatchers.IO) {
        RootShell.vpnshare("stop")
    }

    suspend fun setAutostart(on: Boolean): RootShell.Result = withContext(Dispatchers.IO) {
        RootShell.vpnshare(if (on) "autostart-on" else "autostart-off")
    }
}
