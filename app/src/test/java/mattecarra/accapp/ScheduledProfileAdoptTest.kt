package mattecarra.accapp

import mattecarra.accapp.utils.scheduledProfileToAdopt
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ScheduledProfileAdoptTest {
    @Test fun newerMarkerAdoptsItsId() = assertEquals(7, scheduledProfileToAdopt(7, 2000L, 1_999_000L))

    @Test fun zeroMarkerMeansCustomConfigSoNoProfile() = assertEquals(-1, scheduledProfileToAdopt(0, 2000L, 1000L))

    @Test fun negativeMarkerMeansNoProfile() = assertEquals(-1, scheduledProfileToAdopt(-4, 2000L, 1000L))

    @Test fun markerOlderThanUserChoiceIsIgnored() = assertNull(scheduledProfileToAdopt(7, 1000L, 2_000_000L))

    @Test fun markerSameInstantAsUserChoiceIsIgnored() = assertNull(scheduledProfileToAdopt(7, 2000L, 2_000_000L))

    @Test fun missingIdOrTimeIsIgnored() {
        assertNull(scheduledProfileToAdopt(null, 2000L, 0L))
        assertNull(scheduledProfileToAdopt(7, null, 0L))
        assertNull(scheduledProfileToAdopt(null, null, 0L))
    }
}
