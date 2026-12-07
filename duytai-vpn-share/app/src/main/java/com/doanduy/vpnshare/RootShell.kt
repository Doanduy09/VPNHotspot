package com.doanduy.vpnshare

import java.io.BufferedReader
import java.io.InputStreamReader

object RootShell {
    data class Result(val code: Int, val out: String, val err: String)

    fun run(vararg args: String): Result {
        val cmd = listOf("su", "-c", args.joinToString(" "))
        val p = ProcessBuilder(cmd)
            .redirectErrorStream(false)
            .start()
        val out = p.inputStream.bufferedReader().use(BufferedReader::readText)
        val err = p.errorStream.bufferedReader().use(BufferedReader::readText)
        val code = p.waitFor()
        return Result(code, out.trim(), err.trim())
    }

    fun vpnshare(subcommand: String): Result = run("duytai-vpnshare", subcommand)
}
