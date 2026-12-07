package com.doanduy.vpnshare

import android.os.Bundle
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.lifecycleScope
import com.doanduy.vpnshare.databinding.ActivityMainBinding
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class MainActivity : AppCompatActivity() {
    private lateinit var binding: ActivityMainBinding

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        binding = ActivityMainBinding.inflate(layoutInflater)
        setContentView(binding.root)

        binding.btnStart.setOnClickListener { exec("start", "Đã bật share (nếu VPN + hotspot sẵn)") }
        binding.btnStop.setOnClickListener { exec("stop", "Đã tắt share") }
        binding.btnRefresh.setOnClickListener { refresh() }
        binding.switchAutostart.setOnCheckedChangeListener { _, checked ->
            exec(if (checked) "autostart-on" else "autostart-off", null)
        }
        refresh()
    }

    private fun exec(cmd: String, okToast: String?) {
        lifecycleScope.launch {
            val r = withContext(Dispatchers.IO) { RootShell.vpnshare(cmd) }
            binding.statusText.text = buildString {
                appendLine("cmd: $cmd → exit ${r.code}")
                if (r.out.isNotBlank()) appendLine(r.out)
                if (r.err.isNotBlank()) appendLine(r.err)
            }
            if (okToast != null && r.code == 0) {
                Toast.makeText(this@MainActivity, okToast, Toast.LENGTH_SHORT).show()
            } else if (r.code != 0) {
                Toast.makeText(this@MainActivity, r.err.ifBlank { r.out }.ifBlank { "Lỗi $cmd" }, Toast.LENGTH_LONG).show()
            }
            if (cmd == "status" || cmd.startsWith("autostart") || cmd == "start" || cmd == "stop") {
                // keep panel
            }
        }
    }

    private fun refresh() = exec("status", null)
}
