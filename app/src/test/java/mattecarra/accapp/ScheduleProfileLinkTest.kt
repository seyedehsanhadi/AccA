package mattecarra.accapp

import kotlinx.coroutines.runBlocking
import mattecarra.accapp.acc.Acc
import mattecarra.accapp.acc.ConfigUpdaterEnable
import mattecarra.accapp.database.ScheduleDao
import mattecarra.accapp.djs.DjsInterface
import mattecarra.accapp.djs.DjsSchedule
import mattecarra.accapp.models.AccConfig
import mattecarra.accapp.models.AccaProfile
import mattecarra.accapp.models.ProfileEnables
import mattecarra.accapp.models.Schedule
import mattecarra.accapp.models.ScheduleProfile
import mattecarra.accapp.viewmodel.SchedulesViewModel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class ScheduleProfileLinkTest {
    private val marker = "echo 5 > /data/adb/vr25/acc-data/.acca-sched-profile"
    private val withVoltage = AccConfig(configVoltage = AccConfig.ConfigVoltage("/sys/x", 4100))

    @Before fun accInstance() { Acc.createAccInstance(202107280) }

    private fun schedule(sourceProfileId: Int, once: Boolean = false, boot: Boolean = false) =
        Schedule(true, "2200", once, boot, ScheduleProfile(9, "noche", withVoltage, "", sourceProfileId))

    @Test fun commandRecordsTheSourceProfileAfterTheBody() {
        val c = schedule(5).getCommand()
        assertTrue(c, c.contains("; $marker"))
        assertTrue(c.indexOf("accaScheduleId9;") < c.indexOf(marker))
    }

    @Test fun customConfigRecordsZero() =
        assertTrue(schedule(0).getCommand().contains("echo 0 > /data/adb/vr25/acc-data/.acca-sched-profile"))

    @Test fun markerSitsBeforeDeleteAndBootSuffixes() {
        val c = schedule(5, once = true, boot = true).getCommand()
        assertTrue(c, c.endsWith("$marker; : --delete; : --boot"))
    }

    private class FakeDao(val rows: MutableList<ScheduleProfile>) : ScheduleDao {
        override suspend fun insert(schedule: ScheduleProfile) = 0L
        override suspend fun update(schedule: ScheduleProfile) { rows.replaceAll { if (it.uid == schedule.uid) schedule else it } }
        override suspend fun delete(accaProfile: ScheduleProfile) {}
        override suspend fun deleteById(id: Int) {}
        override suspend fun getScheduleById(id: Int) = rows.firstOrNull { it.uid == id }
        override suspend fun deleteAll() {}
        override suspend fun getBySourceProfile(id: Int) = rows.filter { it.sourceProfileId == id }
    }

    private class FakeDjs(val entries: List<DjsSchedule>, val editOk: Boolean = true) : DjsInterface {
        val edited = mutableListOf<DjsSchedule>()
        override suspend fun list(pattern: String) = entries
        override suspend fun append(line: String) = true
        override suspend fun edit(pattern: String, newLine: String) = true
        override suspend fun edit(schedule: DjsSchedule): Boolean { edited += schedule; return editOk }
        override suspend fun delete(pattern: String) = true
        override suspend fun stop() = true
    }

    private fun djsEntry(id: Int, time: String, enabled: Boolean = true) = DjsSchedule(id, enabled, time, false, false, "old")
    private fun profile(uid: Int, config: AccConfig = withVoltage, enables: ProfileEnables = ProfileEnables(eVoltage = true)) =
        AccaProfile(uid, "Default", config, enables)

    private fun row(uid: Int, name: String, link: Int) = ScheduleProfile(uid, name, withVoltage, "", link)

    @Test fun profileEditReachesLinkedScheduleOnly() = runBlocking {
        val dao = FakeDao(mutableListOf(row(1, "dia", 3), row(2, "noche", 4), row(3, "free", 0)))
        val djs = FakeDjs(listOf(djsEntry(1, "0400"), djsEntry(2, "2200"), djsEntry(3, "0900")))
        val noVoltage = profile(3, enables = ProfileEnables(eVoltage = false))
        SchedulesViewModel.syncProfileSchedules(noVoltage, ConfigUpdaterEnable(), dao, djs)
        assertEquals(listOf(1), djs.edited.map { it.scheduleProfileId })
        assertEquals("0400", djs.edited[0].time)
        assertFalse(djs.edited[0].command, djs.edited[0].command.contains("4100"))
        assertTrue(djs.edited[0].command.contains("echo 3 > /data/adb/vr25/acc-data/.acca-sched-profile"))
        assertEquals(null, dao.rows[0].accConfig.configVoltage.max)
        assertEquals("dia", dao.rows[0].scheduleName)
        assertEquals(3, dao.rows[0].sourceProfileId)
        assertEquals(4100, dao.rows[1].accConfig.configVoltage.max)
        assertEquals(4100, dao.rows[2].accConfig.configVoltage.max)
    }

    @Test fun disabledScheduleStaysDisabled() = runBlocking {
        val dao = FakeDao(mutableListOf(row(1, "dia", 3)))
        val djs = FakeDjs(listOf(djsEntry(1, "0400", enabled = false)))
        SchedulesViewModel.syncProfileSchedules(profile(3), ConfigUpdaterEnable(), dao, djs)
        assertFalse(djs.edited[0].isEnabled)
    }

    @Test fun rowIsLeftAloneWhenDjsEditFails() = runBlocking {
        val dao = FakeDao(mutableListOf(row(1, "dia", 3)))
        val djs = FakeDjs(listOf(djsEntry(1, "0400")), editOk = false)
        SchedulesViewModel.syncProfileSchedules(profile(3, enables = ProfileEnables(eVoltage = false)), ConfigUpdaterEnable(), dao, djs)
        assertEquals(4100, dao.rows[0].accConfig.configVoltage.max)
    }

    @Test fun rowWithoutDjsEntryIsSkipped() = runBlocking {
        val dao = FakeDao(mutableListOf(row(1, "dia", 3)))
        val djs = FakeDjs(emptyList())
        SchedulesViewModel.syncProfileSchedules(profile(3), ConfigUpdaterEnable(), dao, djs)
        assertTrue(djs.edited.isEmpty())
    }

    @Test fun unsavedProfileUidMatchesNothing() = runBlocking {
        val dao = FakeDao(mutableListOf(row(1, "free", 0)))
        val djs = FakeDjs(listOf(djsEntry(1, "0400")))
        SchedulesViewModel.syncProfileSchedules(profile(0), ConfigUpdaterEnable(), dao, djs)
        assertTrue(djs.edited.isEmpty())
    }
}
