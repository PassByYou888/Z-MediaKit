{ Media format center for the Z.* pure Pascal audio/video stack.

  This unit is the single authoritative answer to "which file extensions,
  container and raw formats belong to which codec" for:
    Z.MP3, Z.AAC, Z.FLAC, Z.Opus, Z.h264, Z.h265 and the MediaKit.* units.

  It is data-only: a static table of media file profiles plus lookup helpers
  by extension, MIME type, magic header and container/codec compatibility.
  Every table entry is compiled from the actual library capabilities, so
  callers (demos, importers, network sinks) can validate extensions and route
  files without duplicating switch statements. }
unit MediaKit.FormatCenter;

{$DEFINE FPC_DELPHI_MODE}
{$I ..\dep\Z.Define.inc}
{$POINTERMATH ON}

interface

uses
  SysUtils, Z.Core, MediaKit.Container.Types;

type
  { Concrete on-disk / wire media profiles. A codec can have several profiles:
    for example AAC-LC is carried as raw ADTS (.aac/.adts), inside an ISO BMFF
    MP4 audio container (.m4a/.mp4), or inside Matroska (.mkv/.mka). }
  TMediaFileFormat = (
    mffUnknown,
    mffMP3,          // raw MPEG-1 Layer III frames
    mffAAC_ADTS,     // raw AAC-LC with ADTS framing
    mffM4A,          // ISO BMFF audio container (MP4 family, .m4a)
    mffMP4,          // ISO BMFF video container (.mp4/.m4v)
    mffMKV,          // Matroska container (.mkv/.mka)
    mffFLAC,         // native FLAC file stream ("fLaC" + metadata + frames)
    mffOpusOgg,      // Ogg Opus container (RFC 7845, .opus)
    mffWav,          // RIFF/WAVE PCM interchange file
    mffH264AnnexB,   // raw H.264 Annex-B elementary stream
    mffH265AnnexB,   // raw H.265/HEVC Annex-B elementary stream
    mffY4M,          // YUV4MPEG2 raw video interchange ("YUV4MPEG2")
    mffGIF           // GIF87a/GIF89a image and animation stream
  );

  TMediaFileFormatInfo = record
    Format: TMediaFileFormat;
    Name: string;                 // human readable format name
    CanonicalExtension: string;   // preferred extension, including dot
    Extensions: string;           // all accepted extensions, comma separated
    MimeType: string;
    ContainerName: string;        // container / framing description
    Codec: TCodecKind;            // primary codec carried by this profile
    HasContainerFormat: Boolean;  // True when MediaKit container reader/writer supports it
    ContainerFormat: TContainerFormat;
    IsAudio: Boolean;
    IsVideo: Boolean;
    IsRawElementaryStream: Boolean;
    HeaderDescription: string;    // magic bytes / detection rule
    Capabilities: string;         // concise supported subset summary
  end;

const
  { Maximum leading bytes needed by FormatCenterDetect. }
  cFormatCenterDetectBytes = 64;

{ Table access. Index is 0..FormatCenterCount-1 (mffUnknown is not in table). }
function FormatCenterCount: Integer;
function FormatCenterInfoByIndex(AIndex: Integer): TMediaFileFormatInfo;
function FormatCenterInfo(AFormat: TMediaFileFormat): TMediaFileFormatInfo;

{ Convenience field getters; return '' for mffUnknown. }
function FormatCenterName(AFormat: TMediaFileFormat): string;
function FormatCenterCanonicalExtension(AFormat: TMediaFileFormat): string;
function FormatCenterExtensions(AFormat: TMediaFileFormat): string;
function FormatCenterMimeType(AFormat: TMediaFileFormat): string;

{ Lookups. FindByExtension accepts either a bare extension ('.aac', 'aac')
  or a whole file name/path (the last extension is used). }
function FormatCenterFindByExtension(const AFileNameOrExt: string): TMediaFileFormat;
function FormatCenterFindByMime(const AMimeType: string): TMediaFileFormat;
function FormatCenterFindByName(const AName: string): TMediaFileFormat;

{ Header magic detection over at least the first 64 bytes when available.
  Returns mffUnknown when the header is too short or does not match. This is
  a container/stream sniffing heuristic, not a full validity parser. }
function FormatCenterDetect(const AHeader: TBytes): TMediaFileFormat;

{ Format capability matrix. }
function FormatCenterSupportsCodec(AFormat: TMediaFileFormat;
  ACodec: TCodecKind): Boolean;
function ContainerFormatSupportsCodec(AContainer: TContainerFormat;
  ACodec: TCodecKind): Boolean;
function FormatCenterCodecExtensions(ACodec: TCodecKind): string;
function FormatCenterDescribe(AFormat: TMediaFileFormat): string;

{ Human readable summary of the whole registry, one line per profile. }
function FormatCenterDump: string;

implementation

const
  cFormatCount = Ord(High(TMediaFileFormat));
  cFormatTable: array[TMediaFileFormat] of TMediaFileFormatInfo =
  (
    (Format: mffUnknown;
     Name: 'Unknown';
     CanonicalExtension: '';
     Extensions: '';
     MimeType: '';
     ContainerName: 'none';
     Codec: ckUnknown;
     HasContainerFormat: False;
     ContainerFormat: cfMP4;
     IsAudio: False;
     IsVideo: False;
     IsRawElementaryStream: False;
     HeaderDescription: 'no match';
     Capabilities: ''),

    (Format: mffMP3;
     Name: 'MP3 (MPEG-1 Layer III)';
     CanonicalExtension: '.mp3';
     Extensions: '.mp3';
     MimeType: 'audio/mpeg';
     ContainerName: 'raw MPEG audio frames (no container)';
     Codec: ckMP3;
     HasContainerFormat: False;
     ContainerFormat: cfMP4;
     IsAudio: True;
     IsVideo: False;
     IsRawElementaryStream: True;
     HeaderDescription: 'ID3 tag or MPEG frame sync (0xFF Ex/Fx)';
     Capabilities: 'MPEG-1 Layer III encode/decode; 32000/44100/48000 Hz; mono/stereo'),

    (Format: mffAAC_ADTS;
     Name: 'AAC-LC ADTS';
     CanonicalExtension: '.aac';
     Extensions: '.aac,.adts';
     MimeType: 'audio/aac';
     ContainerName: 'ADTS raw frame stream (no outer container)';
     Codec: ckAAC;
     HasContainerFormat: False;
     ContainerFormat: cfMP4;
     IsAudio: True;
     IsVideo: False;
     IsRawElementaryStream: True;
     HeaderDescription: 'ADTS sync 12 bits 0xFFF with layer=00';
     Capabilities: 'AAC-LC only; 13 standard AAC sample rates (7350..96000 Hz); mono/stereo'),

    (Format: mffM4A;
     Name: 'M4A (ISO BMFF audio container)';
     CanonicalExtension: '.m4a';
     Extensions: '.m4a,.mp4';
     MimeType: 'audio/mp4';
     ContainerName: 'ISO BMFF (ftyp/mdat/moov), audio profile';
     Codec: ckAAC;
     HasContainerFormat: True;
     ContainerFormat: cfMP4;
     IsAudio: True;
     IsVideo: False;
     IsRawElementaryStream: False;
     HeaderDescription: 'ISO BMFF box size + ftyp at offset 4 (brand M4A)';
     Capabilities: 'AAC-LC, FLAC, Opus or MP3 audio in MP4 container; native Z.AAC M4A writer outputs AAC-LC'),

    (Format: mffMP4;
     Name: 'MP4 (ISO BMFF audio/video container)';
     CanonicalExtension: '.mp4';
     Extensions: '.mp4,.m4v';
     MimeType: 'video/mp4';
     ContainerName: 'ISO BMFF (ftyp/mdat/moov)';
     Codec: ckH264;
     HasContainerFormat: True;
     ContainerFormat: cfMP4;
     IsAudio: True;
     IsVideo: True;
     IsRawElementaryStream: False;
     HeaderDescription: 'ISO BMFF box size + ftyp at offset 4';
     Capabilities: 'video H.264 (avc1+avcC) / H.265 (hvc1+hvcC); audio MP3/AAC/FLAC/Opus; one video + one audio track'),

    (Format: mffMKV;
     Name: 'Matroska (MKV/MKA container)';
     CanonicalExtension: '.mkv';
     Extensions: '.mkv,.mka';
     MimeType: 'video/x-matroska';
     ContainerName: 'Matroska / EBML (Segment, Info, Tracks, Clusters)';
     Codec: ckH264;
     HasContainerFormat: True;
     ContainerFormat: cfMKV;
     IsAudio: True;
     IsVideo: True;
     IsRawElementaryStream: False;
     HeaderDescription: 'EBML magic 1A 45 DF A3';
     Capabilities: 'video H.264 / H.265; audio MP3/AAC/FLAC/Opus; SimpleBlock lacing=0; .mka is audio-only Matroska'),

    (Format: mffFLAC;
     Name: 'FLAC (native file stream)';
     CanonicalExtension: '.flac';
     Extensions: '.flac';
     MimeType: 'audio/flac';
     ContainerName: 'native FLAC ("fLaC" + metadata blocks + frames)';
     Codec: ckFLAC;
     HasContainerFormat: True;
     ContainerFormat: cfFLAC;
     IsAudio: True;
     IsVideo: False;
     IsRawElementaryStream: False;
     HeaderDescription: 'fLaC marker 66 4C 61 43 at offset 0';
     Capabilities: '8/16/24/32-bit PCM; 1..8 channels; fixed-block encode, fixed/variable-block decode; STREAMINFO patch + MD5'),

    (Format: mffOpusOgg;
     Name: 'Ogg Opus';
     CanonicalExtension: '.opus';
     Extensions: '.opus';
     MimeType: 'audio/ogg';
     ContainerName: 'Ogg pages (RFC 3533) carrying OpusHead/OpusTags (RFC 7845)';
     Codec: ckOpus;
     HasContainerFormat: False;
     ContainerFormat: cfMKV;
     IsAudio: True;
     IsVideo: False;
     IsRawElementaryStream: False;
     HeaderDescription: 'OggS at offset 0 and OpusHead packet in first page';
     Capabilities: 'Opus CELT-only subset; 48000 Hz output; 2.5/5/10/20 ms; mono/stereo; NB..FB'),

    (Format: mffWav;
     Name: 'WAV (RIFF/WAVE PCM)';
     CanonicalExtension: '.wav';
     Extensions: '.wav,.wave';
     MimeType: 'audio/wav';
     ContainerName: 'RIFF/WAVE (PCM or IEEE float audio)';
     Codec: ckUnknown; // uncompressed PCM, not a compressed Z codec
     HasContainerFormat: False;
     ContainerFormat: cfMP4;
     IsAudio: True;
     IsVideo: False;
     IsRawElementaryStream: False;
     HeaderDescription: 'RIFF at offset 0 and WAVE at offset 8';
     Capabilities: 'PCM WAV interchange decoded/encoded by Z.MP3, Z.AAC, Z.FLAC and Z.Opus; 8/16/24/32-bit PCM, 32-bit float'),

    (Format: mffH264AnnexB;
     Name: 'H.264 Annex-B elementary stream';
     CanonicalExtension: '.h264';
     Extensions: '.h264,.264';
     MimeType: 'video/h264';
     ContainerName: 'raw Annex-B NAL units (start codes 00 00 00 01 / 00 00 01)';
     Codec: ckH264;
     HasContainerFormat: False;
     ContainerFormat: cfMP4;
     IsAudio: False;
     IsVideo: True;
     IsRawElementaryStream: True;
     HeaderDescription: '00 00 01 / 00 00 00 01 + SPS(0x67)/PPS(0x68)/IDR(0x65)/slice NAL';
     Capabilities: 'Baseline profile (profile_idc 66), 8-bit 4:2:0 (YV12), IDR + P slices, no B frames; x64 AVX2/SIMD paths'),

    (Format: mffH265AnnexB;
     Name: 'H.265/HEVC Annex-B elementary stream';
     CanonicalExtension: '.h265';
     Extensions: '.h265,.265,.hevc';
     MimeType: 'video/h265';
     ContainerName: 'raw Annex-B NAL units (start codes 00 00 00 01 / 00 00 01)';
     Codec: ckH265;
     HasContainerFormat: False;
     ContainerFormat: cfMP4;
     IsAudio: False;
     IsVideo: True;
     IsRawElementaryStream: True;
     HeaderDescription: '00 00 01 / 00 00 00 01 + HEVC VPS/SPS/PPS (NAL types 32/33/34, first byte 0x40/0x42/0x44)';
     Capabilities: 'IRAP/IDR intra-only subset; 8-bit 4:2:0; CTB 16x16; dimensions must align to 16 (e.g. 1920x1088)'),

    (Format: mffY4M;
     Name: 'YUV4MPEG2 raw video';
     CanonicalExtension: '.y4m';
     Extensions: '.y4m';
     MimeType: 'video/x-yuv4mpeg';
     ContainerName: 'YUV4MPEG2 stream header + FRAME-tagged YV12 frames';
     Codec: ckUnknown;
     HasContainerFormat: False;
     ContainerFormat: cfMP4;
     IsAudio: False;
     IsVideo: True;
     IsRawElementaryStream: True;
     HeaderDescription: 'YUV4MPEG2 token at offset 0';
     Capabilities: 'test/interchange I/O for H.264/H.265 encoders: 4:2:0 YV12 frames'),

    (Format: mffGIF;
     Name: 'GIF (Graphics Interchange Format 87a/89a)';
     CanonicalExtension: '.gif';
     Extensions: '.gif';
     MimeType: 'image/gif';
     ContainerName: 'GIF87a/GIF89a stream (LSD, GCT/LCT, image blocks, extensions)';
     Codec: ckGIF;
     HasContainerFormat: False;
     ContainerFormat: cfMP4;
     IsAudio: False;
     IsVideo: True;
     IsRawElementaryStream: False;
     HeaderDescription: '"GIF87a" or "GIF89a" at offset 0';
     Capabilities: 'pure Pascal LZW decode/encode; GCT/LCT up to 256 colors; GCE transparency/delay/disposal; interlacing; NETSCAPE2.0 looping; delta-optimized animation frames')
  );

function FormatCenterCount: Integer;
begin
  { Exclude mffUnknown, which is table slot 0. }
  Result := cFormatCount;
end;

function FormatCenterInfoByIndex(AIndex: Integer): TMediaFileFormatInfo;
var
  F: TMediaFileFormat;
begin
  FillChar(Result, SizeOf(Result), 0);
  if (AIndex < 0) or (AIndex >= cFormatCount) then
    Exit;
  F := TMediaFileFormat(AIndex + 1);
  Result := cFormatTable[F];
end;

function FormatCenterInfo(AFormat: TMediaFileFormat): TMediaFileFormatInfo;
begin
  if AFormat = mffUnknown then
    FillChar(Result, SizeOf(Result), 0)
  else
    Result := cFormatTable[AFormat];
end;

function FormatCenterName(AFormat: TMediaFileFormat): string;
begin
  if AFormat = mffUnknown then
    Result := 'Unknown'
  else
    Result := cFormatTable[AFormat].Name;
end;

function FormatCenterCanonicalExtension(AFormat: TMediaFileFormat): string;
begin
  if AFormat = mffUnknown then
    Result := ''
  else
    Result := cFormatTable[AFormat].CanonicalExtension;
end;

function FormatCenterExtensions(AFormat: TMediaFileFormat): string;
begin
  if AFormat = mffUnknown then
    Result := ''
  else
    Result := cFormatTable[AFormat].Extensions;
end;

function FormatCenterMimeType(AFormat: TMediaFileFormat): string;
begin
  if AFormat = mffUnknown then
    Result := ''
  else
    Result := cFormatTable[AFormat].MimeType;
end;

function NormalizeExtToken(const AExt: string): string;
var
  S: string;
begin
  S := LowerCase(Trim(AExt));
  if (S <> '') and (S[1] = '.') then
    Delete(S, 1, 1);
  Result := '.' + S;
end;

function FormatCenterFindByExtension(const AFileNameOrExt: string): TMediaFileFormat;
var
  Ext: string;
  F: TMediaFileFormat;
  List: string;
  P, Len: Integer;
  Token: string;
begin
  Result := mffUnknown;
  if Trim(AFileNameOrExt) = '' then
    Exit;
  Ext := ExtractFileExt(AFileNameOrExt);
  if Ext = '' then
    Ext := AFileNameOrExt;
  Ext := NormalizeExtToken(Ext);
  if Ext = '.' then
    Exit;
  { Prefer the format whose canonical extension is an exact match. This keeps
    ambiguous aliases such as .mp4 (M4A accepts .mp4 as an alias, but MP4 is
    the canonical container profile) deterministic. }
  for F := Succ(Low(TMediaFileFormat)) to High(TMediaFileFormat) do
    if LowerCase(cFormatTable[F].CanonicalExtension) = Ext then
      begin
        Result := F;
        Exit;
      end;
  for F := Succ(Low(TMediaFileFormat)) to High(TMediaFileFormat) do
    begin
      List := LowerCase(cFormatTable[F].Extensions);
      P := 1;
      Len := Length(List);
      while P <= Len do
        begin
          while (P <= Len) and (List[P] = ' ') do
            Inc(P);
          Token := '';
          while (P <= Len) and (List[P] <> ',') do
            begin
              Token := Token + List[P];
              Inc(P);
            end;
          if (Token <> '') and (Token = Ext) then
            begin
              Result := F;
              Exit;
            end;
          Inc(P);
        end;
    end;
end;

function FormatCenterFindByMime(const AMimeType: string): TMediaFileFormat;
var
  Mime: string;
  F: TMediaFileFormat;
  P: Integer;
begin
  Result := mffUnknown;
  Mime := LowerCase(Trim(AMimeType));
  P := Pos(';', Mime); // strip parameters such as ;codecs=...
  if P > 0 then
    Mime := Trim(Copy(Mime, 1, P - 1));
  if Mime = '' then
    Exit;
  for F := Succ(Low(TMediaFileFormat)) to High(TMediaFileFormat) do
    if LowerCase(cFormatTable[F].MimeType) = Mime then
      begin
        Result := F;
        Exit;
      end;
end;

function FormatCenterFindByName(const AName: string): TMediaFileFormat;
var
  N: string;
  F: TMediaFileFormat;
begin
  Result := mffUnknown;
  N := LowerCase(Trim(AName));
  if N = '' then
    Exit;
  for F := Succ(Low(TMediaFileFormat)) to High(TMediaFileFormat) do
    if LowerCase(cFormatTable[F].Name) = N then
      begin
        Result := F;
        Exit;
      end;
end;

function HeaderStartsWith(const AHeader: TBytes; const AOffset: Integer;
  const AMagic: array of Byte): Boolean;
var
  i: Integer;
begin
  Result := False;
  if AOffset < 0 then
    Exit;
  if Length(AHeader) < AOffset + Length(AMagic) then
    Exit;
  for i := 0 to High(AMagic) do
    if AHeader[AOffset + i] <> AMagic[i] then
      Exit;
  Result := True;
end;

function HeaderContainsAscii(const AHeader: TBytes; const AText: string): Boolean;
var
  i, j, Limit: Integer;
begin
  Result := False;
  if (Length(AHeader) = 0) or (AText = '') then
    Exit;
  Limit := Length(AHeader) - Length(AText);
  for i := 0 to Limit do
    begin
      j := 1;
      while (j <= Length(AText)) and
        (AHeader[i + j - 1] = Ord(AText[j])) do
        Inc(j);
      if j > Length(AText) then
        begin
          Result := True;
          Exit;
        end;
    end;
end;

function IsAnnexBStartCode(const AHeader: TBytes; AOffset: Integer;
  out ANalPos: Integer): Boolean;
begin
  Result := False;
  ANalPos := 0;
  if AOffset + 4 <= Length(AHeader) then
    begin
      if (AHeader[AOffset] = 0) and (AHeader[AOffset + 1] = 0) and
        (AHeader[AOffset + 2] = 0) and (AHeader[AOffset + 3] = 1) then
        begin
          ANalPos := AOffset + 4;
          Exit(True);
        end;
      if (AHeader[AOffset] = 0) and (AHeader[AOffset + 1] = 0) and
        (AHeader[AOffset + 2] = 1) then
        begin
          ANalPos := AOffset + 3;
          Exit(True);
        end;
    end;
end;

function FormatCenterDetect(const AHeader: TBytes): TMediaFileFormat;
var
  nalPos: Integer;
  b0, b1: Byte;
begin
  Result := mffUnknown;
  if Length(AHeader) = 0 then
    Exit;
  { Containers / framed streams with fixed signatures first. }
  if HeaderStartsWith(AHeader, 0, [$66, $4C, $61, $43]) then // fLaC
    Exit(mffFLAC);
  if HeaderStartsWith(AHeader, 0, [$52, $49, $46, $46]) and
    HeaderStartsWith(AHeader, 8, [$57, $41, $56, $45]) then // RIFF/WAVE
    Exit(mffWav);
  if HeaderStartsWith(AHeader, 0, [$1A, $45, $DF, $A3]) then // EBML
    Exit(mffMKV);
  if HeaderStartsWith(AHeader, 0,
    [$59, $55, $56, $34, $4D, $50, $45, $47, $32]) then // YUV4MPEG2
    Exit(mffY4M);
  if (Length(AHeader) >= 6) and
    (AHeader[0] = Ord('G')) and (AHeader[1] = Ord('I')) and (AHeader[2] = Ord('F')) and
    (AHeader[3] = Ord('8')) and ((AHeader[4] = Ord('7')) or (AHeader[4] = Ord('9'))) and
    (AHeader[5] = Ord('a')) then // GIF87a / GIF89a
    Exit(mffGIF);
  if HeaderStartsWith(AHeader, 0, [$4F, $67, $67, $53]) then // OggS
    begin
      if HeaderContainsAscii(AHeader, 'OpusHead') then
        Exit(mffOpusOgg);
      Exit(mffUnknown);
    end;
  if (Length(AHeader) >= 12) and
    (AHeader[4] = Ord('f')) and (AHeader[5] = Ord('t')) and
    (AHeader[6] = Ord('y')) and (AHeader[7] = Ord('p')) then
    begin
      { Major brand starts at offset 8; M4A audio profile uses 'M4A '. }
      if (AHeader[8] = Ord('M')) and (AHeader[9] = Ord('4')) and
        (AHeader[10] = Ord('A')) then
        Exit(mffM4A);
      Exit(mffMP4);
    end;
  { Raw audio. }
  if HeaderStartsWith(AHeader, 0, [$49, $44, $33]) then // ID3 tag
    Exit(mffMP3);
  b0 := AHeader[0];
  if Length(AHeader) >= 2 then
    begin
      b1 := AHeader[1];
      { ADTS: 12-bit sync 0xFFF, layer bits must be 00. }
      if (b0 = $FF) and ((b1 and $F6) = $F0) then
        Exit(mffAAC_ADTS);
      { MPEG-1/2 Layer III frame sync: layer bits = 01 (bit patterns 01). }
      if (b0 = $FF) and ((b1 and $E0) = $E0) and ((b1 and $06) = $02) then
        Exit(mffMP3);
    end;
  { Raw Annex-B video: inspect first NAL header after start code. }
  if IsAnnexBStartCode(AHeader, 0, nalPos) and (nalPos < Length(AHeader)) then
    begin
      b0 := AHeader[nalPos];
      { HEVC VPS/SPS/PPS: 2-byte NAL header, type = (b0 >> 1) & 0x3F. }
      if (b0 in [$40, $42, $44]) and
        ((nalPos + 1 >= Length(AHeader)) or ((AHeader[nalPos + 1] and $07) = 1)) then
        Exit(mffH265AnnexB);
      { H.264 SPS/PPS/IDR/SEI/AUD/slice. }
      if (b0 and $1F) in [$05, $06, $07, $08, $09, $01] then
        Exit(mffH264AnnexB);
      { Generic HEVC NAL types (0..63) with layer id/temporal id check. }
      if ((b0 and $80) = 0) and (nalPos + 1 < Length(AHeader)) and
        ((AHeader[nalPos + 1] and $07) = 1) then
        Exit(mffH265AnnexB);
    end;
end;

function ContainerFormatSupportsCodec(AContainer: TContainerFormat;
  ACodec: TCodecKind): Boolean;
begin
  Result := False;
  case AContainer of
    cfMP4:
      Result := ACodec in [ckH264, ckH265, ckMP3, ckAAC, ckFLAC, ckOpus];
    cfMKV:
      Result := ACodec in [ckH264, ckH265, ckMP3, ckAAC, ckFLAC, ckOpus];
    cfFLAC:
      Result := ACodec = ckFLAC;
  end;
end;

function FormatCenterSupportsCodec(AFormat: TMediaFileFormat;
  ACodec: TCodecKind): Boolean;
begin
  Result := False;
  if AFormat = mffUnknown then
    Exit;
  if cFormatTable[AFormat].HasContainerFormat then
    begin
      if ACodec = cFormatTable[AFormat].Codec then
        Exit(True);
      { .m4a is the audio profile of cfMP4; it accepts the same audio codecs. }
      if AFormat = mffM4A then
        Exit(ACodec in [ckAAC, ckFLAC, ckOpus, ckMP3]);
      Exit(ContainerFormatSupportsCodec(cFormatTable[AFormat].ContainerFormat,
        ACodec));
    end;
  { Raw elementary streams carry exactly one codec. }
  Result := (ACodec <> ckUnknown) and (ACodec = cFormatTable[AFormat].Codec);
end;

function FormatCenterCodecExtensions(ACodec: TCodecKind): string;
begin
  case ACodec of
    ckMP3: Result := '.mp3 (raw); .mp4/.m4a/.mkv/.mka (container)';
    ckAAC: Result := '.aac,.adts (raw ADTS); .m4a,.mp4 (MP4 container); .mkv,.mka (Matroska)';
    ckFLAC: Result := '.flac (native); .m4a,.mp4 (MP4 container); .mkv,.mka (Matroska)';
    ckOpus: Result := '.opus (Ogg Opus); .mp4/.m4a/.mkv/.mka (container)';
    ckH264: Result := '.h264,.264 (raw Annex-B); .mp4 (MP4 container); .mkv (Matroska)';
    ckH265: Result := '.h265,.265,.hevc (raw Annex-B); .mp4 (MP4 container); .mkv (Matroska)';
    ckGIF: Result := '.gif (GIF87a/GIF89a; still image and animation)';
  else
    Result := '';
  end;
end;

function FormatCenterDescribe(AFormat: TMediaFileFormat): string;
var
  Info: TMediaFileFormatInfo;
begin
  if AFormat = mffUnknown then
    Exit('Unknown media format');
  Info := cFormatTable[AFormat];
  Result :=
    'format: ' + Info.Name + #13#10 +
    'extensions: ' + Info.Extensions + ' (canonical ' +
      Info.CanonicalExtension + ')' + #13#10 +
    'mime: ' + Info.MimeType + #13#10 +
    'container: ' + Info.ContainerName + #13#10 +
    'codec: ' + CodecKindName(Info.Codec) + #13#10 +
    'magic: ' + Info.HeaderDescription + #13#10 +
    'capabilities: ' + Info.Capabilities;
end;

function FormatCenterDump: string;
var
  i: Integer;
  Info: TMediaFileFormatInfo;
begin
  Result := '';
  for i := 0 to FormatCenterCount - 1 do
    begin
      Info := FormatCenterInfoByIndex(i);
      Result := Result + FormatCenterDescribe(Info.Format) + #13#10#13#10;
    end;
end;

end.
