package com.timora.nativeapp.data

import org.junit.Assert.*
import org.junit.Test

class FixCollectorTest {
    private fun fix(accuracy: Float, lat: Double = 55.0, lon: Double = 83.0, mock: Boolean = false, age: Long = 0L) =
        RawFix(lat, lon, accuracy, mock, age)

    @Test fun stopsAsSoonAsAFixIsGoodEnough() {
        val collector = FixCollector()
        assertFalse(collector.offer(fix(80f)))
        assertTrue(collector.offer(fix(20f)))
        assertEquals(20.0, (collector.result() as LocationOutcome.Found).fix.accuracy, 0.001)
    }
    @Test fun keepsTheMostAccurateOfSeveralFixes() {
        val collector = FixCollector()
        collector.offer(fix(90f, lat = 55.1)); collector.offer(fix(40f, lat = 55.2)); collector.offer(fix(70f, lat = 55.3))
        val found = (collector.result() as LocationOutcome.Found).fix
        assertEquals(55.2, found.latitude, 0.0001); assertEquals(40.0, found.accuracy, 0.001)
    }
    @Test fun mockedLocationIsNeverAccepted() {
        val collector = FixCollector()
        collector.offer(fix(10f))
        assertTrue(collector.offer(fix(5f, mock = true)))                      // останавливаемся сразу
        assertEquals(LocationFailure.SIMULATED, (collector.result() as LocationOutcome.Failed).reason)
    }
    @Test fun staleFixFromPhoneMemoryIsIgnored() {
        val collector = FixCollector()
        assertFalse(collector.offer(fix(10f, age = 60_000L)))
        assertEquals(LocationFailure.TIMEOUT, (collector.result() as LocationOutcome.Failed).reason)
        assertTrue(collector.offer(fix(10f, age = 5_000L)))
    }
    @Test fun unknownAccuracyAndBrokenCoordinatesAreSkipped() {
        val collector = FixCollector()
        assertFalse(collector.offer(fix(-1f)))
        assertFalse(collector.offer(fix(10f, lat = Double.NaN)))
        assertFalse(collector.offer(fix(10f, lat = 120.0)))
        assertFalse(collector.offer(fix(10f, lon = 200.0)))
        assertNull(collector.best)
    }
    @Test fun noFixAtAllIsATimeout() {
        assertEquals(LocationFailure.TIMEOUT, (FixCollector().result() as LocationOutcome.Failed).reason)
    }
    @Test fun tooInaccurateFixIsRefusedBeforeTheServerWouldRefuseIt() {
        val collector = FixCollector()
        collector.offer(fix(400f))
        val failed = collector.result() as LocationOutcome.Failed
        assertEquals(LocationFailure.INACCURATE, failed.reason)
        assertTrue(failed.message, failed.message.contains("±400 м"))
        // Ровно на границе серверного порога — принимаем.
        val edge = FixCollector().also { it.offer(fix(FixCollector.MAX_ACCURACY)) }
        assertTrue(edge.result() is LocationOutcome.Found)
    }
    @Test fun failureMessagesTellWhatToDo() {
        assertTrue(LocationFailure.DENIED.opensAppSettings); assertTrue(LocationFailure.APPROXIMATE.opensAppSettings)
        assertTrue(LocationFailure.DISABLED.opensLocationSettings)
        assertTrue(LocationFailure.APPROXIMATE.message().contains("точную"))
        assertTrue(LocationFailure.DISABLED.message().contains("Включите"))
        assertTrue(LocationFailure.TIMEOUT.message().contains("окну"))
        assertFalse(LocationFailure.TIMEOUT.opensAppSettings || LocationFailure.TIMEOUT.opensLocationSettings)
    }
}
