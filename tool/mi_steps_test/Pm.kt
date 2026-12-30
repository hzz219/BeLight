package android.content.pm
class ApplicationInfo {
    companion object { const val FLAG_SYSTEM = 1; const val FLAG_UPDATED_SYSTEM_APP = 128 }
    var enabled = true
    var flags = FLAG_SYSTEM
}
class Provider {
    var authority = "com.miui.providers.steps"
    var exported = true
    var enabled = true
    val applicationInfo = ApplicationInfo()
}
class PackageManager {
    companion object { const val FEATURE_TELEPHONY = "android.hardware.telephony"; const val PERMISSION_GRANTED = 0 }
    var phone = true
    var provider: Provider? = Provider()
    fun resolveContentProvider(name: String, flags: Int) =
        provider.takeIf { name == "com.miui.providers.steps" && flags == 0 }
    fun hasSystemFeature(name: String) = phone && name == FEATURE_TELEPHONY
}
