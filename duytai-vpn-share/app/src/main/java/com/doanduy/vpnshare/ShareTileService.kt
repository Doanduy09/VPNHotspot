package com.doanduy.vpnshare

import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import androidx.annotation.RequiresApi
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

@RequiresApi(24)
class ShareTileService : TileService() {
    private val job = Job()
    private val scope = CoroutineScope(Dispatchers.Main.immediate + job)

    override fun onStartListening() {
        refresh()
    }

    override fun onClick() {
        scope.launch {
            val st = ShareController.status()
            if (st.running) {
                ShareController.stop()
                stopService(Intent(this@ShareTileService, ShareForegroundService::class.java))
            } else {
                val r = ShareController.start(wait = true)
                if (r.ok) {
                    val i = Intent(this@ShareTileService, ShareForegroundService::class.java)
                    if (Build.VERSION.SDK_INT >= 26) startForegroundService(i) else startService(i)
                }
            }
            refresh()
        }
    }

    override fun onDestroy() {
        job.cancel()
        super.onDestroy()
    }

    private fun refresh() {
        scope.launch {
            val st = ShareController.status()
            qsTile?.apply {
                state = if (st.running) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
                label = "VPN Share"
                subtitle = if (Build.VERSION.SDK_INT >= 29) {
                    if (st.running) "${st.vpn}→${st.tether}" else "Tắt"
                } else null
                updateTile()
            }
        }
    }
}
