package com.doanduy.vpnshare

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.lifecycleScope
import com.doanduy.vpnshare.databinding.ActivityMainBinding
import kotlinx.coroutines.launch

class MainActivity : AppCompatActivity() {
    private lateinit var binding: ActivityMainBinding
    private var refreshing = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        binding = ActivityMainBinding.inflate(layoutInflater)
        setContentView(binding.root)
        maybeAskNotifPermission()

        binding.btnStart.setOnClickListener {
            lifecycleScope.launch {
                setBusy(true)
                val r = ShareController.start(wait = binding.switchWait.isChecked)
                toast(r)
                if (r.ok) {
                    val i = Intent(this@MainActivity, ShareForegroundService::class.java)
                    if (Build.VERSION.SDK_INT >= 26) startForegroundService(i) else startService(i)
                }
                refresh()
                setBusy(false)
            }
        }
        binding.btnStop.setOnClickListener {
            lifecycleScope.launch {
                setBusy(true)
                toast(ShareController.stop())
                stopService(Intent(this@MainActivity, ShareForegroundService::class.java))
                refresh()
                setBusy(false)
            }
        }
        binding.btnRefresh.setOnClickListener { refresh() }
        binding.switchAutostart.setOnCheckedChangeListener { _, checked ->
            if (refreshing) return@setOnCheckedChangeListener
            lifecycleScope.launch {
                toast(ShareController.setAutostart(checked))
                refresh()
            }
        }
        refresh()
    }

    override fun onResume() {
        super.onResume()
        refresh()
    }

    private fun refresh() {
        lifecycleScope.launch {
            refreshing = true
            val st = ShareController.status()
            binding.statusText.text = buildString {
                appendLine("Duytai VPN Share ${st.version}")
                appendLine("running: ${st.running}")
                appendLine("vpn: ${st.vpn.ifBlank { "—" }}")
                appendLine("tether: ${st.tether.ifBlank { "—" }}")
                appendLine("iptables chain: ${st.chain}")
                appendLine("tether_offload_disabled: ${st.offloadDisabled}")
                appendLine("autostart: ${st.autostart}")
                appendLine()
                appendLine("1) Bật v2flyNG  2) Bật Hotspot  3) Bật share")
                appendLine("Magisk module bắt buộc: duytai-vpnshare")
            }
            binding.switchAutostart.isChecked = st.autostart
            binding.btnStart.isEnabled = !st.running
            binding.btnStop.isEnabled = st.running
            refreshing = false
        }
    }

    private fun setBusy(busy: Boolean) {
        binding.btnStart.isEnabled = !busy
        binding.btnStop.isEnabled = !busy
        binding.btnRefresh.isEnabled = !busy
    }

    private fun toast(r: RootShell.Result) {
        Toast.makeText(this, r.message.ifBlank { if (r.ok) "OK" else "Lỗi ${r.code}" }, Toast.LENGTH_LONG).show()
    }

    private fun maybeAskNotifPermission() {
        if (Build.VERSION.SDK_INT < 33) return
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
            == PackageManager.PERMISSION_GRANTED
        ) return
        ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.POST_NOTIFICATIONS), 100)
    }
}
