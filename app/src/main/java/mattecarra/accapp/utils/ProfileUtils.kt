package mattecarra.accapp.utils

import android.content.SharedPreferences
import com.topjohnwu.superuser.Shell
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import mattecarra.accapp.utils.Constants.PROFILE_KEY
import mattecarra.accapp.utils.Constants.PROFILE_SET_AT_KEY

private const val SCHEDULE_MARKER = "/data/adb/vr25/acc-data/.acca-sched-profile"

fun scheduledProfileToAdopt(markerId: Int?, markerMtimeSec: Long?, setAtMs: Long): Int? =
    if (markerId == null || markerMtimeSec == null || markerMtimeSec * 1000 <= setAtMs) null
    else if (markerId <= 0) -1
    else markerId

object ProfileUtils {

    fun getCurrentProfile(sharedPrefs: SharedPreferences): Int
    {
        sharedPrefs.getInt(PROFILE_KEY, -1).also {
            LogExt().d(javaClass.simpleName, "getCurrentProfile()=$it")
            return it
        }
    }

    fun saveCurrentProfile(profileId: Int, sharedPrefs: SharedPreferences)
    {
        LogExt().d(javaClass.simpleName,"saveCurrentProfile($profileId)")
        sharedPrefs.edit().putInt(PROFILE_KEY, profileId).putLong(PROFILE_SET_AT_KEY, System.currentTimeMillis()).apply()
    }

    fun clearCurrentSelectedProfile(sharedPrefs: SharedPreferences)
    {
        LogExt().d(javaClass.simpleName,"clearCurrentSelectedProfile(-1)")
        sharedPrefs.edit().putInt(PROFILE_KEY, -1).putLong(PROFILE_SET_AT_KEY, System.currentTimeMillis()).apply()
    }

    suspend fun adoptScheduledProfile(sharedPrefs: SharedPreferences, profileExists: suspend (Int) -> Boolean)
    {
        try {
            val out = withContext(Dispatchers.IO) { Shell.su("stat -c %Y $SCHEDULE_MARKER && cat $SCHEDULE_MARKER").exec().out }
            val mtimeSec = out.getOrNull(0)?.trim()?.toLongOrNull()
            var id = scheduledProfileToAdopt(out.getOrNull(1)?.trim()?.toIntOrNull(), mtimeSec, sharedPrefs.getLong(PROFILE_SET_AT_KEY, 0L)) ?: return
            if (id > 0 && !profileExists(id)) id = -1
            sharedPrefs.edit().putInt(PROFILE_KEY, id).putLong(PROFILE_SET_AT_KEY, mtimeSec!! * 1000).apply()
        } catch (e: Exception) {
            LogExt().e(javaClass.simpleName, "adoptScheduledProfile failed: ${e.message}")
        }
    }
}