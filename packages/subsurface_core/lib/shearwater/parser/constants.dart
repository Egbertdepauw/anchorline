// SPDX-License-Identifier: LGPL-2.1-or-later
//
// Copyright (C) 2012-2013 Jef Driesen (libdivecomputer)
// Copyright (C) 2026 Egbert de Pauw
//
// Translated to Dart from libdivecomputer's src/shearwater_predator_parser.c,
// src/shearwater_common.h and src/shearwater_petrel.c, and changed for
// Anchorline in 2026. Like the original, this file is free software under
// the GNU Lesser General Public License, version 2.1 or (at your option) any
// later version. See LICENSES/LGPL-2.1.txt and NOTICE.md.

/// Shearwater protocol and dive log constants.
///
/// Ported from libdivecomputer shearwater_predator_parser.c and
/// shearwater_common.c. These are the canonical values from the
/// Shearwater binary format.
library;

// ── Record types (PNF format) ──────────────────────────────────

const int logRecordDiveSample = 0x01;
const int logRecordFreediveSample = 0x02;
const int logRecordAveloSample = 0x03;
const int logRecordOpening0 = 0x10;
const int logRecordOpening1 = 0x11;
const int logRecordOpening2 = 0x12;
const int logRecordOpening3 = 0x13;
const int logRecordOpening4 = 0x14;
const int logRecordOpening5 = 0x15;
const int logRecordOpening6 = 0x16;
const int logRecordOpening7 = 0x17;
const int logRecordOpening8 = 0x18;
const int logRecordOpening9 = 0x19;
const int logRecordClosing0 = 0x20;
const int logRecordClosing1 = 0x21;
const int logRecordClosing2 = 0x22;
const int logRecordClosing3 = 0x23;
const int logRecordClosing4 = 0x24;
const int logRecordClosing5 = 0x25;
const int logRecordClosing6 = 0x26;
const int logRecordClosing7 = 0x27;
const int logRecordClosing8 = 0x28;
const int logRecordClosing9 = 0x29;
const int logRecordInfoEvent = 0x30;
const int logRecordDiveSampleExt = 0xE1;
const int logRecordFinal = 0xFF;

const int infoEventTagLog = 38;

/// First uint16 of a legacy (Predator-like) blob. Any other value in a blob
/// from a Petrel-family computer means PNF.
const int legacyOpeningMarker = 0xFFFF;

/// First uint16 of a legacy blob's last block when that is a final block. The
/// C parser compares with the bare number.
const int legacyFinalBlockMarker = 0xFFFD;

// ── Sample status flags ────────────────────────────────────────

const int statusGasSwitch = 0x01;
const int statusPpo2External = 0x02;
const int statusSetpointHigh = 0x04;
const int statusSc = 0x08;
const int statusOc = 0x10;

// ── Dive modes ─────────────────────────────────────────────────

enum DiveMode {
  cc(0), // Closed Circuit
  ocTec(1), // Open Circuit Technical
  gauge(2),
  ppo2(3),
  sc(4), // Semi-Closed
  cc2(5), // Closed Circuit variant 2
  ocRec(6), // Open Circuit Recreational
  freedive(7),
  avelo(12);

  final int value;
  const DiveMode(this.value);

  static DiveMode fromValue(int v) =>
      DiveMode.values.firstWhere((m) => m.value == v, orElse: () => ocTec);

  bool get isCcr => this == cc || this == cc2 || this == sc;
}

// ── Deco models ────────────────────────────────────────────────

enum DecoModel {
  gf(0), // Buhlmann with Gradient Factors
  vpmb(1),
  vpmbGfs(2),
  dciem(3);

  final int value;
  const DecoModel(this.value);

  static DecoModel fromValue(int v) =>
      DecoModel.values.firstWhere((m) => m.value == v, orElse: () => gf);
}

// ── Air integration modes ──────────────────────────────────────

const int aiOff = 0;
const int aiHpccr = 4;
const int aiOn = 5;
const int aiOnGps = 6;

// ── Units ──────────────────────────────────────────────────────

const int unitsMetric = 0;
const int unitsImperial = 1;

// ── Size constants ─────────────────────────────────────────────

const int szBlock = 0x80; // 128 bytes: legacy header/footer/final block
const int szSamplePredator = 0x10; // 16 bytes
const int szSamplePetrel = 0x20; // 32 bytes
const int szSampleFreedive = 0x08; // 8 bytes per sub-sample

/// Bytes the record type takes at the start of a PNF record. A legacy sample
/// has no type byte; its other bytes are laid out the same.
const int szRecordType = 1;

/// Freedive samples packed in one [logRecordFreediveSample] record.
const int freediveSamplesPerRecord = szSamplePetrel ~/ szSampleFreedive;

// ── Model numbers ──────────────────────────────────────────────
// The models the parser tells apart; names from shearwater_common.h.

const int modelNumberPredator = 2; // PREDATOR
const int modelNumberPetrel = 3; // PETREL
const int modelNumberTeric = 8; // TERIC

// ── Limits ─────────────────────────────────────────────────────

const int maxGasMixes = 20;
const int fixedGasMixes = 10;
const int maxTanks = 6;
const int maxRecords = 10;

/// Opening and closing records 0 up to and including this one must be present.
const int lastRequiredRecord = 4;

/// Of the [fixedGasMixes], the first this many are open-circuit gases and the
/// rest diluents.
const int fixedOcGasMixes = 5;

/// O2 cells in the calibration block and in every sample.
const int o2SensorCount = 3;

// ── Log versions ───────────────────────────────────────────────
// First log version (header field) that has a feature. The C parser compares
// with the bare numbers.

/// Air integration: AI mode, tank pressures and remaining bottom time.
const int logVersionAirIntegration = 7;

/// Dive mode in opening record 4. Before it the mode follows from the samples.
const int logVersionDiveMode = 8;

/// Opening record 5 with transmitter details and the sample interval.
const int logVersionOpening5 = 9;

/// Scrubber stack time. libdivecomputer doesn't read it.
const int logVersionStackTime = 11;

/// Four transmitters, each with an on/off flag and a name.
const int logVersionFourTanks = 13;

/// HP CCR tank pressures in the extended sample.
const int logVersionHpccrSampleExt = 14;

// ── Air integration ────────────────────────────────────────────

/// AI modes before [logVersionFourTanks]: transmitter 1 only, 2 only, or both.
/// Bare numbers in the C parser.
const int aiModeTank1 = 1;
const int aiModeTank2 = 2;
const int aiModeBothTanks = 3;

/// Raw tank pressures from here up are status codes, not pressures: 0xFFFF AI
/// off, 0xFFFE no comms for 90 s, 0xFFFD no comms for 30 s, 0xFFFC not paired.
const int tankPressureSpecialCodes = 0xFFF0;

/// Bits of a raw tank pressure that hold the pressure, in units of 2 psi.
const int tankPressureMask = 0x0FFF;

/// Shift to a raw tank pressure's battery level (0 normal, 1 critical,
/// 2 warning).
const int tankBatteryShift = 12;

/// Bytes per tank pressure (uint16).
const int szTankPressure = 2;

/// Pressures per extended sample, for each of its two groups, and per normal
/// sample.
const int tankPressuresPerSample = 2;

/// Tank pressures in an Avelo sample.
const int tankPressuresPerAveloSample = 1;

/// Tank slot of the extended sample's first pressure (transmitters 3 and 4).
const int extTankSlot = 2;

/// Tank slot of the HP CCR diluent; the oxygen tank is the next one.
const int hpccrTankSlot = 4;

/// Transmitter serial number: 3 BCD bytes.
const int szTankSerial = 3;

/// Transmitter name: 2 characters.
const int szTankName = 2;

/// Transmitters that have a bit in [opening4GtrModeOffset].
const int gtrModeTanks = 4;

/// With at least this many bits set in the GTR mode, those tanks are taken as
/// sidemount.
const int gtrModeSidemountTanks = 2;

// ── O2 sensor calibration ──────────────────────────────────────

/// Raw calibration value to bar per mV.
const double sensorCalibrationDivisor = 100000.0;

/// Extra calibration factor for the Predator. libdivecomputer applies it
/// because the calibrated sensors then match the logged average ppO2.
const double predatorCalibrationFactor = 2.2;

/// Raw factory default calibration. When every sensor in use still has it,
/// they are probably not calibrated and none is used.
const int defaultSensorCalibration = 2100;

// ── Sample layout ──────────────────────────────────────────────
// Byte offsets in a dive sample, counted after the PNF record type
// ([szRecordType]). Bare numbers in shearwater_predator_parser.c
// (`shearwater_predator_parser_samples_foreach`).

const int sampleDepthOffset = 0; // uint16, 1/10 m or ft
const int sampleDecoStopDepthOffset = 2; // uint16, m or ft; 0 = no stop
const int sampleTtsOffset = 4; // uint16, minutes
const int samplePpo2Offset = 6; // 1/100 bar, voted
const int sampleO2Offset = 7; // percent
const int sampleHeOffset = 8; // percent
const int sampleDecoTimeOffset = 9; // minutes: stop time, or NDL
const int sampleStatusOffset = 11; // status flags
const int sampleCell1Offset = 12; // mV
const int sampleTemperatureOffset = 13; // int8, °C or °F
const int sampleCell2Offset = 14; // mV
const int sampleCell3Offset = 15; // mV
const int sampleSetpointOffset = 18; // 1/100 bar, not on the Predator
const int sampleRbtOffset = 21; // minutes; from 0xF0 up a status code
const int sampleCnsOffset = 22; // percent, not on the Predator

/// The two tank pressures (uint16): transmitter 1, then transmitter 2.
const List<int> sampleTankPressureOffsets = [27, 19];

/// First of the extended sample's pressures for transmitters 3 and 4 (uint16).
const int sampleExtTankPressureOffset = 0;

/// First of the extended sample's HP CCR pressures (uint16, 2 psi units with
/// no battery level): diluent, then oxygen.
const int sampleExtHpccrPressureOffset = 4;

// Offsets in a freedive sub-sample, from its start.
const int freedivePressureOffset = 1; // uint16, absolute pressure in mbar

/// libdivecomputer reads an int16 in 1/10 °C here; this parser takes only the
/// first byte.
const int freediveTemperatureOffset = 3;

/// Sample interval in ms when the log doesn't give one.
const int defaultSampleIntervalMs = 10000;

// ── Opening, closing, info and final record layout ─────────────
// Byte offsets from the start of the record, the PNF record type included.
// Bare numbers in shearwater_predator_parser.c. Where the legacy layout (one
// 128-byte block instead of separate records) differs it has its own constant.

const int opening0DiveNumberOffset = 2; // uint16
const int opening0GfLowOffset = 4; // percent
const int opening0GfHighOffset = 5; // percent
const int opening0UnitsOffset = 8; // unitsMetric or unitsImperial
const int opening0StartTimeOffset = 12; // uint32, Unix seconds

/// O2 percentages of the [fixedGasMixes], one byte each.
const int opening0O2Offset = 20;

/// He percentages, one byte per gas: the first [opening0HeCount] in PNF, all
/// [fixedGasMixes] in the legacy block.
const int opening0HeOffset = 30;

/// Gases whose He percentage is in PNF opening record 0; the others are in
/// opening record 1.
const int opening0HeCount = 2;

const int opening1HeOffset = 1; // percent, from gas opening0HeCount on
const int opening1AtmosphericOffset = 16; // uint16, mbar
const int legacyAtmosphericOffset = 47; // uint16, mbar

/// Deco model; the byte after it is the VPM-B conservatism.
const int opening2DecoModelOffset = 18;
const int legacyDecoModelOffset = 67;

const int opening3DensityOffset = 3; // uint16, kg/m³
const int legacyDensityOffset = 83; // uint16, kg/m³

/// Sensor calibration: a byte with one bit per calibrated sensor, then a
/// uint16 calibration value per sensor.
const int opening3CalibrationOffset = 6;
const int legacyCalibrationOffset = 86;

/// Bytes per sensor calibration value (uint16).
const int szSensorCalibration = 2;

const int opening4DiveModeOffset = 1;
const int legacyDiveModeOffset = 112;
const int opening4LogVersionOffset = 16;
const int legacyLogVersionOffset = 127;
const int opening4GasStateOffset = 17; // uint16, one bit per gas: switched on
const int opening4AiModeOffset = 28;

/// `gtrmode` in the C parser: one bit per transmitter.
const int opening4GtrModeOffset = 29;

// Transmitter details. A serial is BCD; neither the C parser nor its header
// gives the unit of the maximum and reserve pressures (uint16).
const int opening5Tank1SerialOffset = 1;
const int opening5Tank1PressureMaxOffset = 6;
const int opening5Tank1PressureReserveOffset = 8;
const int opening5Tank2SerialOffset = 10;
const int opening5Tank2PressureMaxOffset = 15;
const int opening5Tank2PressureReserveOffset = 17;
const int opening5SampleIntervalOffset = 23; // uint16, ms

// Scrubber stack time, not read by libdivecomputer. Closing record 6 has the
// time left at the end of the dive at the same offset.
const int opening6StackTimeOffset = 1; // uint16, seconds; 0 = not tracked
const int record6StackRemainingOffset = 3; // uint16, seconds

const int opening6Tank1EnabledOffset = 19;
const int opening6Tank1NameOffset = 20;
const int opening6Tank2EnabledOffset = 22;
const int opening6Tank2NameOffset = 23;
const int opening6Tank3SerialOffset = 25;
const int opening6Tank3PressureMaxOffset = 28;
const int opening6Tank3PressureReserveOffset = 30;

const int opening7Tank3EnabledOffset = 1;
const int opening7Tank3NameOffset = 2;
const int opening7Tank4SerialOffset = 4;
const int opening7Tank4PressureMaxOffset = 7;
const int opening7Tank4PressureReserveOffset = 9;
const int opening7Tank4EnabledOffset = 11;
const int opening7Tank4NameOffset = 12;

const int closing0MaxDepthOffset = 4; // uint16, 1/10 m or ft; legacy whole
const int closing0DiveTimeOffset = 6; // uint24 seconds; legacy uint16 minutes

const int infoEventTypeOffset = 1;

/// First data word (`w1` in the C parser, uint32): for a tag the compass
/// bearing in degrees, or 0xFFFFFFFF for none.
const int infoEventWord1Offset = 8;

/// Second data word (`w2` in the C parser, uint32): the tag's value.
const int infoEventWord2Offset = 12;

const int finalSerialOffset = 2; // uint32
const int finalFirmwareOffset = 10; // BCD
const int finalModelOffset = 13; // model number, as from idModel

// ── Protocol commands ──────────────────────────────────────────
// First byte of a request or response payload; names from
// shearwater_common.c.

const int rdbiRequest = 0x22; // RDBI_REQUEST, read data by identifier
const int rdbiResponse = 0x62; // RDBI_RESPONSE
const int wdbiRequest = 0x2E; // WDBI_REQUEST, write data by identifier
const int uploadInitRequest = 0x35; // UPLOAD_INIT_REQUEST
const int uploadInitResponse = 0x75; // UPLOAD_INIT_RESPONSE
const int uploadDataRequest = 0x36; // UPLOAD_DATA_REQUEST
const int uploadDataResponse = 0x76; // UPLOAD_DATA_RESPONSE
const int uploadExitRequest = 0x37; // UPLOAD_EXIT_REQUEST
const int uploadExitResponse = 0x77; // UPLOAD_EXIT_RESPONSE
const int nakResponse = 0x7F; // NAK: then the refused command, error code

/// Bytes before the data in an RDBI response and a WDBI request: the command
/// and the 2-byte identifier.
const int szIdentifierHeader = 3;

/// Bytes in a NAK payload: [nakResponse], the refused command, the error code.
const int szNak = 3;

/// Bytes before the maximum-packet field in an upload init response: the
/// command, and a byte with that field's length in its high nibble.
const int szUploadInitHeader = 2;

/// Bytes before the data in an upload block: the command and block number.
const int szBlockHeader = 2;

// Second byte of the upload init request, a bare 0x10 or 0x00 in the C code.
const int uploadCompressed = 0x10;
const int uploadUncompressed = 0x00;

/// Third byte of the upload init request, a bare number in the C code. It
/// matches ISO 14229's addressAndLengthFormatIdentifier for what follows: a
/// 3-byte size (high nibble) and a 4-byte address (low nibble).
const int uploadAddressAndSizeFormat = 0x34;

/// Longest maximum-packet field, in bytes, accepted in an init response.
const int maxPacketFieldLength = 4;

// Packet header bytes, bare numbers in `shearwater_common_transfer`: a request
// starts FF 01, a response 01 FF.
const int packetAddressHost = 0xFF;
const int packetAddressDevice = 0x01;

/// Bytes before the payload: the two bytes above, the length, a zero byte.
const int szPacketHeader = 4;

// ── Error codes (third byte of a NAK) ──────────────────────────
// ISO 14229 negative response codes; the C code only logs them.

const int nrcServiceNotSupported = 0x11;
const int nrcRequestSequenceError = 0x24;
const int nrcResponsePending = 0x78;
const int nrcServiceNotSupportedInActiveSession = 0x7F;

// ── Compression ────────────────────────────────────────────────
// Bare numbers in `shearwater_common_decompress_lre` and `_xor`.

const int lreValueBits = 9; // bits per compressed value
const int lreValueMask = 0x1FF;

/// Set: the other 8 bits are a byte. Clear: they count a run of zero bytes.
const int lreLiteralFlag = 0x100;

/// Bytes per block that is XOR'd with the block before it.
const int xorBlockSize = 32;

// ── Sentinel ───────────────────────────────────────────────────

const int undefined = 0xFFFFFFFF;

// ── RDBI IDs ───────────────────────────────────────────────────

const int idSerial = 0x8010;
const int idFirmware = 0x8011;
const int idHardware = 0x8050;
const int idModel = 0x8060; // model number, 1 byte (libdc f351434)
const int idLogUpload = 0x8021;
const int idTimeLocal = 0x9030;
const int idTimeUtc = 0x9031;
const int idUtcOffset = 0x9032;
const int idDstOffset = 0x9033;

/// Written (WDBI) with one zero byte to shut the connection down, a bare
/// `2E 90 20 00` in shearwater_petrel.c (`shearwater_petrel_device_close`).
const int idShutdown = 0x9020;

/// Offset of the uint32 log base address in the [idLogUpload] response.
const int logUploadBaseAddressOffset = 1;

// ── Log base addresses ─────────────────────────────────────────
// Bare numbers in shearwater_petrel.c, which describes them as below.

const int baseAddressPredator = 0xDD000000; // Predator
const int baseAddressPredatorLike = 0xC0000000; // Predator-like format
const int baseAddressEarlyPnf = 0x90000000; // early PNF without final record
const int baseAddressPnf = 0x80000000; // PNF with final record

// ── Manifest ───────────────────────────────────────────────────

const int manifestAddr = 0xE0000000;
const int manifestSize = 0x600; // 1536 bytes
const int manifestRecordSize = 0x20; // 32 bytes
const int manifestRecordCount = manifestSize ~/ manifestRecordSize; // 48
const int manifestHeaderValid = 0xA5C4;
const int manifestHeaderDeleted = 0x5A23;

// Offsets in a manifest record. The C code reads only the header, the
// fingerprint and the address.
const int manifestDiveNumberOffset = 2; // uint16
const int manifestStartTimeOffset = 4; // uint32, Unix seconds; the fingerprint
const int manifestEndTimeOffset = 8; // uint32, Unix seconds
const int manifestAddressOffset = 20; // uint32, from the log base address
const int manifestEndAddressOffset = 24; // uint32, meaning unknown

/// Bytes in a dive's fingerprint.
const int szFingerprint = 4;

/// Size to request for a dive (`DIVE_SIZE`): the largest 24-bit size. The
/// dive's own end marker ends the download.
const int diveDownloadSize = 0xFFFFFF;
