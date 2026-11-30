package dev.shutterdrop.native_bridge.share

import android.content.Context
import android.content.Intent
import androidx.core.content.FileProvider
import java.io.File

class NativeShareHelper(private val context: Context) {
    fun shareFile(filePath: String, mimeType: String, text: String?): Boolean {
        val file = File(filePath)
        if (!file.exists() || !file.isFile) return false
        val authority = "${context.packageName}.fileprovider"
        val uri = FileProvider.getUriForFile(context, authority, file)

        val intent = Intent(Intent.ACTION_SEND).apply {
            type = mimeType
            putExtra(Intent.EXTRA_STREAM, uri)
            if (!text.isNullOrBlank()) {
                putExtra(Intent.EXTRA_TEXT, text)
            }
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        val chooser = Intent.createChooser(intent, "分享摄影作品").apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        context.startActivity(chooser)
        return true
    }
}
