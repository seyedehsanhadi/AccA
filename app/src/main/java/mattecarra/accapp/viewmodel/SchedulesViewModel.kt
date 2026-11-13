package mattecarra.accapp.viewmodel

import android.app.Application
import android.util.Log
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.MutableLiveData
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import mattecarra.accapp.database.AccaRoomDatabase
import mattecarra.accapp.database.ScheduleDao
import mattecarra.accapp.djs.Djs
import mattecarra.accapp.djs.DjsInterface
import mattecarra.accapp.models.AccaProfile
import mattecarra.accapp.models.AccConfig
import mattecarra.accapp.acc.ConfigUpdaterEnable
import mattecarra.accapp.models.ScheduleProfile
import mattecarra.accapp.models.Schedule
import mattecarra.accapp.utils.LogExt

class SchedulesViewModel(application: Application) : AndroidViewModel(application) {
    val schedules = MutableLiveData<List<Schedule>>()

    private val mSchedulesDao: ScheduleDao
    init {
        val accaDatabase = AccaRoomDatabase.getDatabase(application)
        mSchedulesDao = accaDatabase.scheduleDao()

        viewModelScope.launch {
            try { refreshSchedules() } catch (e: Exception) { Log.e(TAG, "init refresh failed: ${e.message}") }
        }
    }

    // The daemon deletes a fired run-once schedule from its config on its own; without a
    // re-read the UI keeps showing it forever (field report: "the runonce task will not
    // delete itself"). The fragment calls this on every resume so the list always reflects
    // what DJS actually holds.
    fun refresh() = viewModelScope.launch {
        refreshSchedules()
    }

    // DJS is the source of truth: every DB mutation happens only AFTER the corresponding djsc
    // op succeeds, and everything is wrapped so a DJS/shell failure can never silently kill the
    // coroutine (frozen list) or leave the DB and DJS diverged with orphan entries.
    private suspend fun refreshSchedules() {
        try {
            val newSchedules =
                Djs.instance.list()
                    .map { djsSchedule ->
                        withContext(Dispatchers.IO) {
                            async {
                                val scheduleProfile = getScheduleProfileById(djsSchedule.scheduleProfileId)
                                    ?: ScheduleProfile(djsSchedule.scheduleProfileId, "Recovered schedule", AccConfig())
                                        .also { rec -> try { insertScheduleProfile(rec) } catch (e: Exception) {} }
                                // Carry the SAVED gates back, not a fresh all-enabled default. The toggle path rebuilds
                                // the DJS command from this object, so defaulting here silently re-enabled every section
                                // the user had switched off.
                                Schedule(djsSchedule.isEnabled, djsSchedule.time, djsSchedule.executeOnce, djsSchedule.executeOnBoot, scheduleProfile, ConfigUpdaterEnable.fromMask(scheduleProfile.cueMask))
                            }
                        }
                    }.mapNotNull { it.await() }
            schedules.postValue(newSchedules)
        } catch (e: Exception) {
            // DJS unavailable / parse error -> keep the last list and log; never freeze or crash.
            Log.e(TAG, "refreshSchedules failed: ${e.message}")
        }
    }

    fun addSchedule(scheduleName: String, time: String, executeOnce: Boolean, executeOnBoot: Boolean, profile: AccConfig, cue: ConfigUpdaterEnable = ConfigUpdaterEnable(), sourceProfileId: Int = 0) = viewModelScope.launch {
        try {
            val id = insertScheduleProfile(ScheduleProfile(0, scheduleName, profile, cue.toMask(), sourceProfileId))
            val ok = Djs.instance.append(
                Schedule(true, time, executeOnce, executeOnBoot, ScheduleProfile(id, scheduleName, profile, cue.toMask(), sourceProfileId), cue).toDjsSchedule()
            )
            if (!ok) mSchedulesDao.deleteById(id)   // roll back the orphan DB row if the DJS write failed
            refreshSchedules()
        } catch (e: Exception) { Log.e(TAG, "addSchedule failed: ${e.message}") }
    }

    fun editSchedule(id: Int, scheduleName: String, isEnabled: Boolean, time: String, executeOnce: Boolean, executeOnBoot: Boolean, profile: AccConfig, cue: ConfigUpdaterEnable = ConfigUpdaterEnable(), sourceProfileId: Int = 0) = viewModelScope.launch {
        try {
            val scheduleProfile = ScheduleProfile(id, scheduleName, profile, cue.toMask(), sourceProfileId)
            val ok = Djs.instance.edit(
                Schedule(isEnabled, time, executeOnce, executeOnBoot, scheduleProfile, cue).toDjsSchedule()
            )
            if (ok) mSchedulesDao.update(scheduleProfile)   // keep DB in step with DJS only on success
            else LogExt().e(TAG, "editSchedule: DJS edit returned false for id=$id; DB left unchanged")
            refreshSchedules()
        } catch (e: Exception) { Log.e(TAG, "editSchedule failed: ${e.message}") }
    }

    fun removeSchedule(schedule: Schedule) = viewModelScope.launch {
        try {
            val ok = Djs.instance.delete(schedule.toDjsSchedule())
            if (ok) mSchedulesDao.deleteById(schedule.profile.uid)   // delete DB only once the DJS entry is gone
            else LogExt().e(TAG, "removeSchedule: DJS delete returned false for uid=${schedule.profile.uid}; DB left unchanged")
            refreshSchedules()
        } catch (e: Exception) { Log.e(TAG, "removeSchedule failed: ${e.message}") }
    }

    companion object {
        private const val TAG = "SchedulesViewModel"

        suspend fun syncProfileSchedules(profile: AccaProfile, base: ConfigUpdaterEnable, dao: ScheduleDao, djs: DjsInterface = Djs.instance) {
            if (profile.uid <= 0) return
            try {
                val cue = base.forProfile(profile.pEnables)
                val entries = djs.list()
                for (row in dao.getBySourceProfile(profile.uid)) {
                    val entry = entries.firstOrNull { it.scheduleProfileId == row.uid } ?: continue
                    try {
                        val updated = row.copy(accConfig = profile.configForApply(), cueMask = cue.toMask())
                        if (djs.edit(Schedule(entry.isEnabled, entry.time, entry.executeOnce, entry.executeOnBoot, updated, cue).toDjsSchedule())) dao.update(updated)
                        else LogExt().e(TAG, "syncProfileSchedules: DJS edit returned false for id=${row.uid}; DB left unchanged")
                    } catch (e: Exception) { Log.e(TAG, "syncProfileSchedules row ${row.uid} failed: ${e.message}") }
                }
            } catch (e: Exception) { Log.e(TAG, "syncProfileSchedules failed: ${e.message}") }
        }
    }

    private suspend fun insertScheduleProfile(schedule: ScheduleProfile): Int {
        return mSchedulesDao.insert(schedule).toInt()
    }

    private fun deleteScheduleProfile(id: Int) = viewModelScope.launch {
        mSchedulesDao.deleteById(id)
    }

    private fun updateScheduleProfile(schedule: ScheduleProfile) = viewModelScope.launch {
        mSchedulesDao.update(schedule)
    }

    suspend fun getScheduleProfileById(id: Int): ScheduleProfile? {
        return mSchedulesDao.getScheduleById(id)
    }
}
