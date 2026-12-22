package app.optifin.optifin_native_player

import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File

/** Classe à part : un autre plugin peut déclarer le FileProvider d'AndroidX lui-même. */
class UpdateFileProvider : FileProvider()

/**
 * Mise à jour de l'app depuis un APK téléchargé par Dart : contrôle de la signature, autorisation
 * d'installer, puis installateur du système (l'utilisateur confirme toujours).
 */
internal class AppUpdateInstaller(private val context: Context) {
    fun canInstall(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.O || context.packageManager.canRequestPackageInstalls()

    fun openPermission() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        context.startActivity(
            Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}"))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        )
    }

    /** Android refuse un APK signé avec une autre clé ; null si la comparaison est impossible. */
    fun sameSignature(path: String): Boolean? {
        val installed = signatures { flags -> context.packageManager.getPackageInfo(context.packageName, flags) }
        val update = signatures { flags -> context.packageManager.getPackageArchiveInfo(path, flags) }
        return if (installed == null || update == null) null else installed == update
    }

    fun install(path: String) {
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.optifin.updates", File(path))
        context.startActivity(
            Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK),
        )
    }

    @Suppress("DEPRECATION")
    private fun signatures(read: (Int) -> PackageInfo?): Set<String>? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val signing = runCatching { read(PackageManager.GET_SIGNING_CERTIFICATES)?.signingInfo }.getOrNull()
            val signers = signing?.apkContentsSigners?.map { it.toCharsString() }?.toSet()
            if (!signers.isNullOrEmpty()) return signers
        }
        // Android 7 à 8.1, et certaines versions 9 qui ne lisent pas la signature d'un fichier APK.
        val old = runCatching { read(PackageManager.GET_SIGNATURES)?.signatures }.getOrNull()
        return old?.map { it.toCharsString() }?.toSet()?.takeIf { it.isNotEmpty() }
    }
}
