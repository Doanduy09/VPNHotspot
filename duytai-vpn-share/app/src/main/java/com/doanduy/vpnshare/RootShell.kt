package com.doanduy.vpnshare

import java.io.BufferedReader

object RootShell {
    data class Result(val code: Int, val out: String, val err: String) {
        val ok get() = code == 0
        val message get() = when {
            out.isNotBlank() && err.isNotBlank() -> "$out\n$err"
            out.isNotBlank() -> out
            else -> err
        }
    }

    fun run(command: String): Result {
        val p = ProcessBuilder("su", "-c", command)
            .redirectErrorStream(false)
            .start()
        val out = p.inputStream.bufferedReader().use(BufferedReader::readText)
        val err = p.errorStream.bufferedReader().use(BufferedReader::readText)
        return Result(p.waitFor(), out.trim(), err.trim())
    }

    fun vpnshare(vararg args: String): Result =
        run(args.joinToString(" ", prefix = "duytai-vpnshare "))
}
