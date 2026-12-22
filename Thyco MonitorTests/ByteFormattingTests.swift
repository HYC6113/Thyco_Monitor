import Testing
@testable import Thyco_Monitor

@Suite
struct ByteFormattingTests {
    @Test func byteUnitsDoNotRoundPastTheirThreshold() {
        #expect(ByteFormatting.formatBytes(1_023) == "1023 B")
        #expect(ByteFormatting.formatBytes(1_024) == "1.0 KB")
        #expect(ByteFormatting.formatBytes(1_048_575) == "1.0 MB")
        #expect(ByteFormatting.formatBytes(1_073_741_823) == "1.0 GB")
        #expect(ByteFormatting.formatBytes(1_099_511_627_775) == "1.0 TB")
        #expect(ByteFormatting.formatBytes(1_024, decimals: 0) == "1 KB")
    }

    @Test func rateUnitsDoNotRoundPastTheirThreshold() {
        #expect(ByteFormatting.formatBytesPerSecond(0) == "0.0 KB/s")
        #expect(ByteFormatting.formatBytesPerSecond(999_949) == "999.9 KB/s")
        #expect(ByteFormatting.formatBytesPerSecond(999_950) == "1.0 MB/s")
        #expect(ByteFormatting.formatBytesPerSecond(999_999) == "1.0 MB/s")
        #expect(ByteFormatting.formatBytesPerSecond(-999_999) == "-1.0 MB/s")
        #expect(ByteFormatting.formatBytesPerSecond(999_999_999) == "1.0 GB/s")
        #expect(ByteFormatting.formatBytesPerSecond(1_000_000) == "1.0 MB/s")
    }
}
