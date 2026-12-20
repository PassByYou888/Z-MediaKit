unit MediaKit.Container.Codec;

{ Codec-side helpers for Z.Container:
    - Annex-B NAL scanning and access-unit splitting for the native H.264 and
      H.265 encoders;
    - avcC / hvcC configuration record building and parsing;
    - minimal SPS parsers to recover width/height and HEVC profile metadata;
    - length-prefixed sample packing/unpacking used by MP4 and Matroska;
    - MPEG-1 Layer III frame scanning for the native Z.MP3 encoder output.

  The container library does not decode video or audio itself. It only
  repackages already encoded samples and restores Annex-B / MP3 streams when
  asked, so the codecs stay decoupled and independently testable. }

{$DEFINE FPC_DELPHI_MODE}
{$I ..\dep\Z.Define.inc}
{$POINTERMATH ON}

interface

uses
  SysUtils, Classes, Math, Z.Core,
  MediaKit.Container.Types;

type
  TAnnexBNal = record
    Data: TBytes;
    NalType: Integer;
    RefIdc: Integer;
  end;
  TAnnexBNalArray = array of TAnnexBNal;

  TAnnexBFrame = record
    Data: TBytes;       { length-prefixed NALs, ready for MP4/MKV }
    IsKey: Boolean;
  end;
  TAnnexBFrameArray = array of TAnnexBFrame;

  TMP3Info = record
    Valid: Boolean;
    SampleRate: Integer;
    Channels: Integer;
    BitrateKbps: Integer;
    FrameCount: Integer;
  end;

  { Generic raw audio stream info returned by TContainerAudioCodec parse.
    Keeping this independent of MP3 lets future audio codecs (FLAC, etc.)
    reuse the same container pipeline. }
  TContainerAudioStreamInfo = record
    Valid: Boolean;
    Codec: TCodecKind;
    SampleRate: Integer;
    Channels: Integer;
    BitrateKbps: Integer;
    FrameCount: Integer;
    { Codec/container specific additions (backward compatible tail). }
    FrameSamples: Integer;       // default PCM frames per encoded frame
    BitsPerSample: Integer;      // FLAC source bit depth, 0 when unknown
    CodecPrivate: TBytes;        // canonical private data (ASC/STREAMINFO/OpusHead)
  end;

  { Codec class hierarchy.

    TContainerCodec is the common base for video and audio codecs. Container
    writers (MP4/MKV) only talk to these virtual class methods; they never
    branch on a concrete codec. To add a codec such as FLAC, derive from
    TContainerAudioCodec, implement the virtual methods below, and register
    the class in FindAudioCodec / FindCodecByMp4Entry. }
  TContainerCodec = class;
  TContainerVideoCodec = class;
  TContainerAudioCodec = class;
  TContainerCodecClass = class of TContainerCodec;
  TContainerVideoCodecClass = class of TContainerVideoCodec;
  TContainerAudioCodecClass = class of TContainerAudioCodec;

  TContainerCodec = class
  public
    class function Kind: TCodecKind; virtual; abstract;
    class function TrackKind: TTrackKind; virtual; abstract;
    class function DisplayName: string; virtual;
    { Matroska CodecID, e.g. V_MPEG4/ISO/AVC or A_MPEG/L3. }
    class function MkvCodecID: string; virtual; abstract;
    { MP4 sample entry fourcc written by the muxer, e.g. avc1 / mp4a. }
    class function Mp4SampleEntryFourCC: string; virtual; abstract;
    { True when AEntry (fourcc read from stsd) belongs to this codec;
      handles aliases such as avc3 / hev1 / mp3. }
    class function MatchesMp4Entry(const AEntry: string): Boolean; virtual;
    { MP4 configuration box inside the sample entry, e.g. avcC / hvcC.
      Empty when the codec stores configuration differently (MP3 esds). }
    class function ConfigBoxFourCC: string; virtual;
    class function RequiresCodecPrivate: Boolean; virtual;
    { Build the payload of the MP4 sample entry (without the outer size +
      fourcc box header). The MP4 writer wraps this in Mp4SampleEntryFourCC. }
    class function BuildMP4SampleEntry(AWidth, AHeight, ASampleRate, AChannels,
      ABitrateKbps: Integer; const ACodecPrivate: TBytes): TBytes; virtual; abstract;
    { Convert an MP4 configuration child box into the library's canonical
      CodecPrivate form (ASC for AAC, fLaC+STREAMINFO for FLAC, OpusHead for
      Opus, avcC/hvcC for video). Default copies boxes matching ConfigBoxFourCC. }
    class function DecodeMp4ConfigBox(const ABoxType: string;
      const ABoxData: TBytes; out ACodecPrivate: TBytes): Boolean; virtual;
    { Matroska CodecDelay / SeekPreRoll in nanoseconds (0 = omit). }
    class function MkvCodecDelayNs(const ACodecPrivate: TBytes): UInt64; virtual;
    class function MkvSeekPreRollNs(const ACodecPrivate: TBytes): UInt64; virtual;
  end;

  TContainerVideoCodec = class(TContainerCodec)
  public
    class function ParseRawStream(const AData: TBytes;
      out ACodecPrivate: TBytes; out AWidth, AHeight: Integer;
      out AFrames: TAnnexBFrameArray; out AError: string): Boolean; virtual; abstract;
    class function GetParamNals(const ACodecPrivate: TBytes;
      out ANals: TAnnexBNalArray; out ANalLengthSize: Integer): Boolean;
      virtual; abstract;
  end;

  TContainerAudioCodec = class(TContainerCodec)
  public
    { Default sample duration in track timescale ticks for one encoded frame. }
    class function AudioFrameDurationTicks(ASampleRate: Integer): Int64; virtual; abstract;
    { Same, but may inspect CodecPrivate (FLAC max block size etc.). }
    class function AudioFrameDurationTicksForPrivate(ASampleRate: Integer;
      const ACodecPrivate: TBytes): Int64; virtual;
    class function ValidateAudioParameters(ASampleRate, AChannels,
      ABitrateKbps: Integer; const ACodecPrivate: TBytes;
      out AError: string): Boolean; virtual;
    { Parse a raw elementary audio stream into container-ready frames.
      Optional for codecs that are only used through pre-framed samples. }
    class function ParseRawStream(const AData: TBytes; out ASamples: TBytesArray;
      out AInfo: TContainerAudioStreamInfo; out AError: string): Boolean; virtual;
    { Detailed parse: also returns per-frame PCM duration for variable-frame
      codecs (FLAC block sizes, Opus packet duration). }
    class function ParseRawStreamEx(const AData: TBytes;
      out ASamples: TBytesArray; out ADurations: TArray<Integer>;
      out AInfo: TContainerAudioStreamInfo; out AError: string): Boolean; virtual;
  end;

  TH264VideoCodec = class(TContainerVideoCodec)
  public
    class function Kind: TCodecKind; override;
    class function TrackKind: TTrackKind; override;
    class function MkvCodecID: string; override;
    class function Mp4SampleEntryFourCC: string; override;
    class function MatchesMp4Entry(const AEntry: string): Boolean; override;
    class function ConfigBoxFourCC: string; override;
    class function BuildMP4SampleEntry(AWidth, AHeight, ASampleRate, AChannels,
      ABitrateKbps: Integer; const ACodecPrivate: TBytes): TBytes; override;
    class function ParseRawStream(const AData: TBytes;
      out ACodecPrivate: TBytes; out AWidth, AHeight: Integer;
      out AFrames: TAnnexBFrameArray; out AError: string): Boolean; override;
    class function GetParamNals(const ACodecPrivate: TBytes;
      out ANals: TAnnexBNalArray; out ANalLengthSize: Integer): Boolean;
      override;
  end;

  TH265VideoCodec = class(TContainerVideoCodec)
  public
    class function Kind: TCodecKind; override;
    class function TrackKind: TTrackKind; override;
    class function MkvCodecID: string; override;
    class function Mp4SampleEntryFourCC: string; override;
    class function MatchesMp4Entry(const AEntry: string): Boolean; override;
    class function ConfigBoxFourCC: string; override;
    class function BuildMP4SampleEntry(AWidth, AHeight, ASampleRate, AChannels,
      ABitrateKbps: Integer; const ACodecPrivate: TBytes): TBytes; override;
    class function ParseRawStream(const AData: TBytes;
      out ACodecPrivate: TBytes; out AWidth, AHeight: Integer;
      out AFrames: TAnnexBFrameArray; out AError: string): Boolean; override;
    class function GetParamNals(const ACodecPrivate: TBytes;
      out ANals: TAnnexBNalArray; out ANalLengthSize: Integer): Boolean;
      override;
  end;

  TMP3AudioCodec = class(TContainerAudioCodec)
  public
    class function Kind: TCodecKind; override;
    class function TrackKind: TTrackKind; override;
    class function MkvCodecID: string; override;
    class function Mp4SampleEntryFourCC: string; override;
    class function MatchesMp4Entry(const AEntry: string): Boolean; override;
    class function RequiresCodecPrivate: Boolean; override;
    class function AudioFrameDurationTicks(ASampleRate: Integer): Int64; override;
    class function ValidateAudioParameters(ASampleRate, AChannels,
      ABitrateKbps: Integer; const ACodecPrivate: TBytes;
      out AError: string): Boolean; override;
    class function BuildMP4SampleEntry(AWidth, AHeight, ASampleRate, AChannels,
      ABitrateKbps: Integer; const ACodecPrivate: TBytes): TBytes; override;
    class function ParseRawStream(const AData: TBytes; out ASamples: TBytesArray;
      out AInfo: TContainerAudioStreamInfo; out AError: string): Boolean; override;
  end;

TAACAudioCodec = class(TContainerAudioCodec)
  public
    class function Kind: TCodecKind; override;
    class function TrackKind: TTrackKind; override;
    class function MkvCodecID: string; override;
    class function Mp4SampleEntryFourCC: string; override;
    class function MatchesMp4Entry(const AEntry: string): Boolean; override;
    class function RequiresCodecPrivate: Boolean; override;
    class function AudioFrameDurationTicks(ASampleRate: Integer): Int64; override;
    class function ValidateAudioParameters(ASampleRate, AChannels,
      ABitrateKbps: Integer; const ACodecPrivate: TBytes;
      out AError: string): Boolean; override;
    class function BuildMP4SampleEntry(AWidth, AHeight, ASampleRate, AChannels,
      ABitrateKbps: Integer; const ACodecPrivate: TBytes): TBytes; override;
    class function ParseRawStream(const AData: TBytes; out ASamples: TBytesArray;
      out AInfo: TContainerAudioStreamInfo; out AError: string): Boolean; override;
  end;

  TFLACAudioCodec = class(TContainerAudioCodec)
  public
    class function Kind: TCodecKind; override;
    class function TrackKind: TTrackKind; override;
    class function MkvCodecID: string; override;
    class function Mp4SampleEntryFourCC: string; override;
    class function MatchesMp4Entry(const AEntry: string): Boolean; override;
    class function ConfigBoxFourCC: string; override;
    class function RequiresCodecPrivate: Boolean; override;
    class function AudioFrameDurationTicks(ASampleRate: Integer): Int64; override;
    class function AudioFrameDurationTicksForPrivate(ASampleRate: Integer;
      const ACodecPrivate: TBytes): Int64; override;
    class function ValidateAudioParameters(ASampleRate, AChannels,
      ABitrateKbps: Integer; const ACodecPrivate: TBytes;
      out AError: string): Boolean; override;
    class function BuildMP4SampleEntry(AWidth, AHeight, ASampleRate, AChannels,
      ABitrateKbps: Integer; const ACodecPrivate: TBytes): TBytes; override;
    class function DecodeMp4ConfigBox(const ABoxType: string;
      const ABoxData: TBytes; out ACodecPrivate: TBytes): Boolean; override;
    class function ParseRawStream(const AData: TBytes; out ASamples: TBytesArray;
      out AInfo: TContainerAudioStreamInfo; out AError: string): Boolean; override;
    class function ParseRawStreamEx(const AData: TBytes;
      out ASamples: TBytesArray; out ADurations: TArray<Integer>;
      out AInfo: TContainerAudioStreamInfo; out AError: string): Boolean; override;
  end;

  TOpusAudioCodec = class(TContainerAudioCodec)
  public
    class function Kind: TCodecKind; override;
    class function TrackKind: TTrackKind; override;
    class function MkvCodecID: string; override;
    class function Mp4SampleEntryFourCC: string; override;
    class function MatchesMp4Entry(const AEntry: string): Boolean; override;
    class function ConfigBoxFourCC: string; override;
    class function RequiresCodecPrivate: Boolean; override;
    class function AudioFrameDurationTicks(ASampleRate: Integer): Int64; override;
    class function ValidateAudioParameters(ASampleRate, AChannels,
      ABitrateKbps: Integer; const ACodecPrivate: TBytes;
      out AError: string): Boolean; override;
    class function BuildMP4SampleEntry(AWidth, AHeight, ASampleRate, AChannels,
      ABitrateKbps: Integer; const ACodecPrivate: TBytes): TBytes; override;
    class function DecodeMp4ConfigBox(const ABoxType: string;
      const ABoxData: TBytes; out ACodecPrivate: TBytes): Boolean; override;
    class function ParseRawStream(const AData: TBytes; out ASamples: TBytesArray;
      out AInfo: TContainerAudioStreamInfo; out AError: string): Boolean; override;
    class function ParseRawStreamEx(const AData: TBytes;
      out ASamples: TBytesArray; out ADurations: TArray<Integer>;
      out AInfo: TContainerAudioStreamInfo; out AError: string): Boolean; override;
    class function MkvCodecDelayNs(const ACodecPrivate: TBytes): UInt64; override;
    class function MkvSeekPreRollNs(const ACodecPrivate: TBytes): UInt64; override;
  end;

function FindVideoCodec(ACodec: TCodecKind): TContainerVideoCodecClass;
function FindAudioCodec(ACodec: TCodecKind): TContainerAudioCodecClass;
function FindCodecClass(ACodec: TCodecKind): TContainerCodecClass;
function FindCodecByMp4Entry(const AEntry: string): TContainerCodecClass;
function FindCodecByMkvID(const ACodecID: string): TContainerCodecClass;

function H264NalType(const ANal: TBytes): Integer;
function H265NalType(const ANal: TBytes): Integer;
function SplitAnnexB(const AData: TBytes): TAnnexBNalArray;
function DetectAnnexBCodec(const ANals: TAnnexBNalArray): TCodecKind;

function ParseH264SPS(const ASps: TBytes; out AWidth, AHeight,
  AProfileIdc, ACompatFlags, ALevelIdc: Integer): Boolean;
function BuildAVCC(const ASps, APps: TBytes): TBytes;
function ParseAVCC(const AConfig: TBytes; out ASpsList, APpsList: TBytesArray;
  out ANalLengthSize: Integer): Boolean;

function ParseH265SPS(const ASps: TBytes; out AWidth, AHeight,
  AChromaFormatIdc, ALumaMinus8, AChromaMinus8: Integer;
  out AProfileByte: Byte; out ACompatFlags: LongWord;
  out AConstraint: TBytes; out ALevelIdc: Byte): Boolean;
function BuildHEVCC(const AVps, ASps, APps: TBytes): TBytes;
function ParseHEVCC(const AConfig: TBytes; out ANals: TAnnexBNalArray;
  out ANalLengthSize: Integer): Boolean;

{ Convert a raw Annex-B H.264/H.265 byte stream into container-ready
  access units (length-prefixed VCL NALs) plus avcC/hvcC codec private data
  and parsed picture geometry. }
function AccessUnitsFromAnnexB(const AData: TBytes;
  out ACodec: TCodecKind; out ACodecPrivate: TBytes;
  out AWidth, AHeight: Integer; out AFrames: TAnnexBFrameArray;
  out AError: string): Boolean;

function GetCodecPrivateParamNals(ACodec: TCodecKind;
  const ACodecPrivate: TBytes; out ANals: TAnnexBNalArray;
  out ANalLengthSize: Integer): Boolean;

{ Append start-code prefixed parameter sets (from avcC/hvcC) and a
  length-prefixed sample to an Annex-B output buffer. }
function AppendCodecPrivateAnnexB(var ADst: TByteBuffer; ACodec: TCodecKind;
  const ACodecPrivate: TBytes; out ANalLengthSize: Integer): Boolean;
function AppendSampleAnnexB(var ADst: TByteBuffer; const ASample: PByte;
  ASampleSize: Int64; ANalLengthSize: Integer): Boolean;

function ParseMP3Header(const AHeader: TBytes; out ASampleRate, AChannels,
  ABitrateKbps, AFrameBytes: Integer): Boolean;
function ParseMP3Frames(const AData: TBytes; out AFrames: TBytesArray;
  out AInfo: TMP3Info): Boolean;
function ParseMP3File(const AFileName: string; out AFrames: TBytesArray;
  out AInfo: TMP3Info; out AError: string): Boolean;
function ParseMP3Stream(AStream: TCore_Stream; out AFrames: TBytesArray;
  out AInfo: TMP3Info; out AError: string): Boolean;

{ Audio helpers shared with the encoder/player/demux layers. }
function AACIsADTS(const AData: TBytes; AOffset: Integer): Boolean;
function AACWriteADTSHeader(ASampleRate, AChannels, APayloadBytes: Integer;
  ADst: PByte): Integer;
function AACBuildADTSHeader(ASampleRate, AChannels, APayloadBytes: Integer): TBytes;
function AACBuildAudioSpecificConfig(ASampleRate, AChannels: Integer;
  out ASC: TBytes; out AError: string): Boolean;
function OpusBuildOpusHead(AChannels, AInputSampleRate, APreSkip: Integer): TBytes;
function OpusParseOpusHead(const AData: TBytes; out AChannels,
  AInputSampleRate, APreSkip: Integer): Boolean;
function OpusPacketDurationSamples48(const APacket: TBytes; out AError: string): Integer;
function DetectRawAudioCodec(const AData: TBytes): TCodecKind;

implementation

uses
  Z.FLAC.Types, Z.FLAC.Decoder, Z.FLAC.Metadata;

function H264NalType(const ANal: TBytes): Integer;
begin
  if Length(ANal) > 0 then
    Result := ANal[0] and $1F
  else
    Result := -1;
end;

function H265NalType(const ANal: TBytes): Integer;
begin
  if Length(ANal) > 0 then
    Result := (ANal[0] shr 1) and $3F
  else
    Result := -1;
end;

function TrimTrailingZeros(const AData: TBytes; AStart, AEnd: Integer): TBytes;
var
  n: Integer;
begin
  while (AEnd > AStart) and (AData[AEnd - 1] = 0) do
    Dec(AEnd);
  n := AEnd - AStart;
  Result := nil;
  if n > 0 then
    begin
      SetLength(Result, n);
      CopyPtr(@AData[AStart], @Result[0], n);
    end;
end;

function SplitAnnexB(const AData: TBytes): TAnnexBNalArray;
var
  i, n, startPos, endPos, count: Integer;
  nal: TBytes;
begin
  Result := nil;
  n := Length(AData);
  if n < 3 then
    Exit;
  count := 0;
  startPos := -1;
  i := 0;
  while i + 2 < n do
    begin
      if (AData[i] = 0) and (AData[i + 1] = 0) and (AData[i + 2] = 1) then
        begin
          if startPos >= 0 then
            begin
              endPos := i;
              nal := TrimTrailingZeros(AData, startPos, endPos);
              if Length(nal) > 0 then
                begin
                  SetLength(Result, count + 1);
                  Result[count].Data := nal;
                  Result[count].NalType := -1;
                  Result[count].RefIdc := 0;
                  Inc(count);
                end;
            end;
          startPos := i + 3;
          i := startPos;
        end
      else
        Inc(i);
    end;
  if startPos >= 0 then
    begin
      endPos := n;
      nal := TrimTrailingZeros(AData, startPos, endPos);
      if Length(nal) > 0 then
        begin
          SetLength(Result, count + 1);
          Result[count].Data := nal;
          Result[count].NalType := -1;
          Result[count].RefIdc := 0;
          Inc(count);
        end;
    end;
end;

function DetectAnnexBCodec(const ANals: TAnnexBNalArray): TCodecKind;
var
  i, t264, t265: Integer;
  HasH265Param, HasH264Param: Boolean;
begin
  Result := ckUnknown;
  HasH265Param := False;
  HasH264Param := False;
  for i := 0 to Length(ANals) - 1 do
    begin
      t264 := H264NalType(ANals[i].Data);
      t265 := H265NalType(ANals[i].Data);
      if t265 in [32, 33, 34] then
        HasH265Param := True;
      if t264 in [7, 8] then
        HasH264Param := True;
    end;
  if HasH265Param and (not HasH264Param) then
    Exit(ckH265);
  if HasH264Param and (not HasH265Param) then
    Exit(ckH264);
  { Fallback for streams that only contain slices: inspect the first NAL. }
  if Length(ANals) > 0 then
    begin
      t264 := H264NalType(ANals[0].Data);
      t265 := H265NalType(ANals[0].Data);
      if t265 in [16..23, 32..34] then
        Exit(ckH265);
      if t264 in [1..8] then
        Exit(ckH264);
    end;
end;

function ParseH264SPS(const ASps: TBytes; out AWidth, AHeight,
  AProfileIdc, ACompatFlags, ALevelIdc: Integer): Boolean;
var
  rbsp, payload: TBytes;
  r: TBitReader;
  chromaFormat, i, j, listSize, lastScale, nextScale, deltaScale: Integer;
  profile, compat, level: Integer;
  spsId, log2FrameNum, pocType, log2Poc, numRefCycles: LongWord;
  widthMbs, heightMapUnits, cropL, cropR, cropT, cropB: LongWord;
  frameMbsOnly, cropping: Integer;
  tmpUE: LongWord;
  tmpSE: Int64;
begin
  Result := False;
  AWidth := 0;
  AHeight := 0;
  AProfileIdc := 0;
  ACompatFlags := 0;
  ALevelIdc := 0;
  if Length(ASps) < 4 then
    Exit;
  AProfileIdc := ASps[1];
  ACompatFlags := ASps[2];
  ALevelIdc := ASps[3];
  payload := BytesCopy(ASps, 1, Length(ASps) - 1);
  rbsp := EBSPToRBSP(payload);
  r := TBitReader.Create(rbsp);
  try
    profile := r.ReadBits(8);
    compat := r.ReadBits(8);
    level := r.ReadBits(8);
    spsId := r.ReadUE;
    chromaFormat := 1;
    if profile in [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135] then
      begin
        chromaFormat := r.ReadUE;
        if chromaFormat = 3 then
          r.ReadBit; { separate_colour_plane_flag }
        r.ReadUE; { bit_depth_luma_minus8 }
        r.ReadUE; { bit_depth_chroma_minus8 }
        r.ReadBit; { qpprime_y_zero_transform_bypass_flag }
        if r.ReadBit <> 0 then
          begin
            if chromaFormat <> 3 then
              listSize := 8
            else
              listSize := 12;
            for i := 0 to listSize - 1 do
              begin
                if r.ReadBit <> 0 then
                  begin
                    if i < 6 then
                      j := 16
                    else
                      j := 64;
                    lastScale := 8;
                    nextScale := 8;
                    while j > 0 do
                      begin
                        if nextScale <> 0 then
                          begin
                            deltaScale := Integer(r.ReadSE);
                            nextScale := (lastScale + deltaScale + 256) mod 256;
                            if nextScale <> 0 then
                              lastScale := nextScale;
                          end;
                        Dec(j);
                      end;
                  end;
              end;
          end;
      end;
    log2FrameNum := r.ReadUE;
    pocType := r.ReadUE;
    if pocType = 0 then
      log2Poc := r.ReadUE
    else if pocType = 1 then
      begin
        r.ReadBit; { delta_pic_order_always_zero_flag }
        r.ReadSE;  { offset_for_non_ref_pic }
        r.ReadSE;  { offset_for_top_to_bottom_field }
        numRefCycles := r.ReadUE;
        if numRefCycles > 255 then
          Exit;
        i := 0;
        while i < Integer(numRefCycles) do
          begin
            r.ReadSE;
            Inc(i);
          end;
      end;
    tmpUE := r.ReadUE; { max_num_ref_frames }
    r.ReadBit; { gaps_in_frame_num_value_allowed_flag }
    widthMbs := r.ReadUE;
    heightMapUnits := r.ReadUE;
    frameMbsOnly := r.ReadBit;
    if frameMbsOnly = 0 then
      r.ReadBit; { mb_adaptive_frame_field_flag }
    r.ReadBit; { direct_8x8_inference_flag }
    cropping := r.ReadBit;
    cropL := 0;
    cropR := 0;
    cropT := 0;
    cropB := 0;
    if cropping <> 0 then
      begin
        cropL := r.ReadUE;
        cropR := r.ReadUE;
        cropT := r.ReadUE;
        cropB := r.ReadUE;
      end;
    if (widthMbs > 4096) or (heightMapUnits > 4096) then
      Exit;
    AWidth := (Integer(widthMbs) + 1) * 16;
    if frameMbsOnly <> 0 then
      AHeight := (Integer(heightMapUnits) + 1) * 16
    else
      AHeight := (Integer(heightMapUnits) + 1) * 32;
    { Crop units for 4:2:0: 2 horizontal, 2*field vertical samples. }
    if cropping <> 0 then
      begin
        if chromaFormat = 1 then
          begin
            AWidth := AWidth - (Integer(cropL) + Integer(cropR)) * 2;
            if frameMbsOnly <> 0 then
              AHeight := AHeight - (Integer(cropT) + Integer(cropB)) * 2
            else
              AHeight := AHeight - (Integer(cropT) + Integer(cropB)) * 4;
          end
        else
          begin
            AWidth := AWidth - (Integer(cropL) + Integer(cropR));
            if frameMbsOnly <> 0 then
              AHeight := AHeight - (Integer(cropT) + Integer(cropB))
            else
              AHeight := AHeight - (Integer(cropT) + Integer(cropB)) * 2;
          end;
      end;
    Result := (AWidth > 0) and (AHeight > 0) and
      (AWidth <= 16384) and (AHeight <= 16384);
  finally
    r.Free;
  end;
end;

function BuildAVCC(const ASps, APps: TBytes): TBytes;
var
  b: TByteBuffer;
begin
  Result := nil;
  if (Length(ASps) < 4) or (Length(APps) < 1) then
    Exit;
  b := TByteBuffer.Create;
  try
    b.AddByte(1); { configurationVersion }
    b.AddByte(ASps[1]); { AVCProfileIndication }
    b.AddByte(ASps[2]); { profile_compatibility }
    b.AddByte(ASps[3]); { AVCLevelIndication }
    b.AddByte($FF); { reserved '111111' + lengthSizeMinusOne = 3 (4 bytes) }
    b.AddByte($E1); { reserved '111' + numOfSequenceParameterSets = 1 }
    b.AddUInt16(Length(ASps));
    b.AddBytes(ASps);
    b.AddByte(1); { numOfPictureParameterSets }
    b.AddUInt16(Length(APps));
    b.AddBytes(APps);
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

function ParseAVCC(const AConfig: TBytes; out ASpsList, APpsList: TBytesArray;
  out ANalLengthSize: Integer): Boolean;
var
  p, count, i, len: Integer;
begin
  Result := False;
  ASpsList := nil;
  APpsList := nil;
  ANalLengthSize := 4;
  if Length(AConfig) < 7 then
    Exit;
  if AConfig[0] <> 1 then
    Exit;
  ANalLengthSize := (AConfig[4] and 3) + 1;
  p := 5;
  count := AConfig[p] and $1F;
  Inc(p);
  SetLength(ASpsList, count);
  for i := 0 to count - 1 do
    begin
      if p + 2 > Length(AConfig) then
        Exit;
      len := ReadU16BE(AConfig, p);
      Inc(p, 2);
      if p + len > Length(AConfig) then
        Exit;
      ASpsList[i] := BytesCopy(AConfig, p, len);
      Inc(p, len);
    end;
  if p >= Length(AConfig) then
    Exit;
  count := AConfig[p];
  Inc(p);
  SetLength(APpsList, count);
  for i := 0 to count - 1 do
    begin
      if p + 2 > Length(AConfig) then
        Exit;
      len := ReadU16BE(AConfig, p);
      Inc(p, 2);
      if p + len > Length(AConfig) then
        Exit;
      APpsList[i] := BytesCopy(AConfig, p, len);
      Inc(p, len);
    end;
  Result := (Length(ASpsList) > 0) and (Length(APpsList) > 0);
end;

procedure SkipBits(AR: TBitReader; ACount: Integer);
var
  chunk: Integer;
begin
  while ACount > 0 do
    begin
      if ACount > 32 then
        chunk := 32
      else
        chunk := ACount;
      AR.ReadBits(chunk);
      Dec(ACount, chunk);
    end;
end;

function ParseH265SPS(const ASps: TBytes; out AWidth, AHeight,
  AChromaFormatIdc, ALumaMinus8, AChromaMinus8: Integer;
  out AProfileByte: Byte; out ACompatFlags: LongWord;
  out AConstraint: TBytes; out ALevelIdc: Byte): Boolean;
var
  rbsp, payload: TBytes;
  r: TBitReader;
  maxSubLayers, i, profileSpace, tierFlag, profileIdc: Integer;
  subProfilePresent, subLevelPresent: array of Boolean;
begin
  Result := False;
  AWidth := 0;
  AHeight := 0;
  AChromaFormatIdc := 1;
  ALumaMinus8 := 0;
  AChromaMinus8 := 0;
  AProfileByte := 0;
  ACompatFlags := 0;
  AConstraint := nil;
  ALevelIdc := 0;
  if Length(ASps) < 5 then
    Exit;
  payload := BytesCopy(ASps, 2, Length(ASps) - 2);
  rbsp := EBSPToRBSP(payload);
  r := TBitReader.Create(rbsp);
  try
    r.ReadBits(4); { sps_video_parameter_set_id }
    maxSubLayers := r.ReadBits(3);
    r.ReadBit; { sps_temporal_id_nesting_flag }

    { profile_tier_level(1, maxSubLayers) }
    profileSpace := r.ReadBits(2);
    tierFlag := r.ReadBit;
    profileIdc := r.ReadBits(5);
    AProfileByte := Byte((profileSpace shl 6) or (tierFlag shl 5) or profileIdc);
    ACompatFlags := r.ReadBits(32);
    SetLength(AConstraint, 6);
    for i := 0 to 5 do
      AConstraint[i] := Byte(r.ReadBits(8));
    ALevelIdc := Byte(r.ReadBits(8));
    if maxSubLayers > 0 then
      begin
        SetLength(subProfilePresent, maxSubLayers);
        SetLength(subLevelPresent, maxSubLayers);
        for i := 0 to maxSubLayers - 1 do
          begin
            subProfilePresent[i] := r.ReadBit <> 0;
            subLevelPresent[i] := r.ReadBit <> 0;
          end;
        for i := maxSubLayers to 7 do
          r.ReadBits(2); { reserved_zero_2bits }
        for i := 0 to maxSubLayers - 1 do
          begin
            if subProfilePresent[i] then
              SkipBits(r, 88); { sub_layer profile_tier_level fields }
            if subLevelPresent[i] then
              SkipBits(r, 8);  { sub_layer_level_idc }
          end;
      end;

    r.ReadUE; { sps_seq_parameter_set_id }
    AChromaFormatIdc := Integer(r.ReadUE);
    if AChromaFormatIdc = 3 then
      r.ReadBit; { separate_colour_plane_flag }
    AWidth := Integer(r.ReadUE);
    AHeight := Integer(r.ReadUE);
    if r.ReadBit <> 0 then
      begin
        r.ReadUE; { conf_win_left_offset }
        r.ReadUE; { conf_win_right_offset }
        r.ReadUE; { conf_win_top_offset }
        r.ReadUE; { conf_win_bottom_offset }
      end;
    ALumaMinus8 := Integer(r.ReadUE);
    AChromaMinus8 := Integer(r.ReadUE);
    Result := (AWidth > 0) and (AHeight > 0) and (AWidth <= 16384) and
      (AHeight <= 16384) and (ALumaMinus8 <= 8) and (AChromaMinus8 <= 8);
  finally
    r.Free;
  end;
end;

function BuildHEVCC(const AVps, ASps, APps: TBytes): TBytes;
var
  width, height, chroma, lumaM8, chromaM8: Integer;
  profileByte, levelIdc: Byte;
  compat: LongWord;
  constraint: TBytes;
  b: TByteBuffer;
  count: Integer;

  procedure AddArray(ANalType: Integer; const ANal: TBytes);
  begin
    if Length(ANal) = 0 then
      Exit;
    b.AddByte(Byte(ANalType));
    b.AddUInt16(1);
    b.AddUInt16(Length(ANal));
    b.AddBytes(ANal);
    Inc(count);
  end;

begin
  Result := nil;
  if not ParseH265SPS(ASps, width, height, chroma, lumaM8, chromaM8,
    profileByte, compat, constraint, levelIdc) then
    Exit;
  if Length(constraint) <> 6 then
    Exit;
  b := TByteBuffer.Create;
  try
    b.AddByte(1); { configurationVersion }
    b.AddByte(profileByte);
    b.AddUInt32(compat);
    b.AddBytes(constraint);
    b.AddByte(levelIdc);
    b.AddUInt16($F000); { reserved '1111' + min_spatial_segmentation_idc = 0 }
    b.AddByte($FC); { reserved '111111' + parallelismType = 0 }
    b.AddByte(Byte($FC or (chroma and 3)));
    b.AddByte(Byte($F8 or (lumaM8 and 7)));
    b.AddByte(Byte($F8 or (chromaM8 and 7)));
    b.AddUInt16(0); { avgFrameRate }
    b.AddByte($0F); { constantFrameRate=0, layers=1, nested=1, lenSize=4 }
    count := 0;
    { Count first so numOfArrays is written before the arrays. Build arrays
      into a temporary buffer and prepend the count. }
    b.Clear;
    b.AddByte(1);
    b.AddByte(profileByte);
    b.AddUInt32(compat);
    b.AddBytes(constraint);
    b.AddByte(levelIdc);
    b.AddUInt16($F000);
    b.AddByte($FC);
    b.AddByte(Byte($FC or (chroma and 3)));
    b.AddByte(Byte($F8 or (lumaM8 and 7)));
    b.AddByte(Byte($F8 or (chromaM8 and 7)));
    b.AddUInt16(0);
    b.AddByte($0F);
    if Length(AVps) > 0 then Inc(count);
    if Length(ASps) > 0 then Inc(count);
    if Length(APps) > 0 then Inc(count);
    b.AddByte(Byte(count));
    AddArray(32, AVps);
    AddArray(33, ASps);
    AddArray(34, APps);
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

function ParseHEVCC(const AConfig: TBytes; out ANals: TAnnexBNalArray;
  out ANalLengthSize: Integer): Boolean;
var
  p, numArrays, i, j, numNalus, len, count: Integer;
  hdr: Byte;
begin
  Result := False;
  ANals := nil;
  ANalLengthSize := 4;
  if Length(AConfig) < 23 then
    Exit;
  if AConfig[0] <> 1 then
    Exit;
  ANalLengthSize := (AConfig[21] and 3) + 1;
  numArrays := AConfig[22];
  p := 23;
  count := 0;
  for i := 0 to numArrays - 1 do
    begin
      if p >= Length(AConfig) then
        Exit;
      hdr := AConfig[p];
      Inc(p);
      if p + 2 > Length(AConfig) then
        Exit;
      numNalus := ReadU16BE(AConfig, p);
      Inc(p, 2);
      for j := 0 to numNalus - 1 do
        begin
          if p + 2 > Length(AConfig) then
            Exit;
          len := ReadU16BE(AConfig, p);
          Inc(p, 2);
          if p + len > Length(AConfig) then
            Exit;
          SetLength(ANals, count + 1);
          ANals[count].Data := BytesCopy(AConfig, p, len);
          ANals[count].NalType := hdr and $3F;
          ANals[count].RefIdc := 0;
          Inc(count);
          Inc(p, len);
        end;
    end;
  Result := count > 0;
end;

function IsFirstSliceNal(const ANal: TBytes; ACodec: TCodecKind): Boolean;
var
  payload, rbsp: TBytes;
  r: TBitReader;
begin
  Result := True;
  r := nil;
  try
    if ACodec = ckH264 then
      begin
        if Length(ANal) < 2 then
          Exit;
        payload := BytesCopy(ANal, 1, Length(ANal) - 1);
        rbsp := EBSPToRBSP(payload);
        r := TBitReader.Create(rbsp);
        Result := r.ReadUE = 0; { first_mb_in_slice == 0 }
      end
    else
      begin
        if Length(ANal) < 3 then
          Exit;
        payload := BytesCopy(ANal, 2, Length(ANal) - 2);
        rbsp := EBSPToRBSP(payload);
        r := TBitReader.Create(rbsp);
        Result := r.ReadBit <> 0; { first_slice_segment_in_pic_flag }
      end;
  finally
    r.Free;
  end;
end;

function PackNalArrayLengthPrefixed(const ANals: TAnnexBNalArray): TBytes;
var
  b: TByteBuffer;
  i: Integer;
begin
  b := TByteBuffer.Create;
  try
    for i := 0 to Length(ANals) - 1 do
      begin
        if Length(ANals[i].Data) = 0 then
          Continue;
        b.AddUInt32(Length(ANals[i].Data));
        b.AddBytes(ANals[i].Data);
      end;
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

function AccessUnitsFromAnnexB(const AData: TBytes;
  out ACodec: TCodecKind; out ACodecPrivate: TBytes;
  out AWidth, AHeight: Integer; out AFrames: TAnnexBFrameArray;
  out AError: string): Boolean;
type
  TAU = array of TAnnexBNal;
var
  nals: TAnnexBNalArray;
  i, curCount, frameCount: Integer;
  cur: TAU;
  hasVCL: Boolean;
  codec: TCodecKind;
  t, vpsIdx, spsIdx, ppsIdx: Integer;
  vps, sps, pps: TBytes;
  profile, compat, level, w, h: Integer;
  frame: TAnnexBFrame;
  chroma, lumaM8, chromaM8: Integer;
  h265Profile: Byte;
  h265Compat: LongWord;
  h265Constraint: TBytes;
  h265Level: Byte;

  procedure ClearCur;
  begin
    cur := nil;
    curCount := 0;
    hasVCL := False;
  end;

  procedure AddCur(const ANal: TAnnexBNal);
  begin
    SetLength(cur, curCount + 1);
    cur[curCount] := ANal;
    Inc(curCount);
  end;

  procedure FlushAU;
  var
    k, c: Integer;
    vcls: TAnnexBNalArray;
    key: Boolean;
  begin
    if hasVCL then
      begin
        vcls := nil;
        c := 0;
        key := False;
        for k := 0 to curCount - 1 do
          begin
            if codec = ckH264 then
              t := H264NalType(cur[k].Data)
            else
              t := H265NalType(cur[k].Data);
            if (codec = ckH264) and (t in [1..5]) then
              begin
                SetLength(vcls, c + 1);
                vcls[c] := cur[k];
                Inc(c);
                if t = 5 then key := True;
              end
            else if (codec = ckH265) and (t < 32) then
              begin
                SetLength(vcls, c + 1);
                vcls[c] := cur[k];
                Inc(c);
                if t in [16..23] then key := True;
              end;
          end;
        if c > 0 then
          begin
            frame.Data := PackNalArrayLengthPrefixed(vcls);
            frame.IsKey := key;
            SetLength(AFrames, frameCount + 1);
            AFrames[frameCount] := frame;
            Inc(frameCount);
          end;
      end;
    ClearCur;
  end;

begin
  Result := False;
  ACodec := ckUnknown;
  ACodecPrivate := nil;
  AWidth := 0;
  AHeight := 0;
  AFrames := nil;
  AError := '';
  nals := SplitAnnexB(AData);
  if Length(nals) = 0 then
    begin
      AError := 'no Annex-B NAL units found';
      Exit;
    end;
  codec := DetectAnnexBCodec(nals);
  if not IsSupportedVideoCodec(codec) then
    begin
      AError := 'unsupported or unrecognised Annex-B video stream';
      Exit;
    end;
  ACodec := codec;

  vpsIdx := -1;
  spsIdx := -1;
  ppsIdx := -1;
  for i := 0 to Length(nals) - 1 do
    begin
      if codec = ckH264 then
        t := H264NalType(nals[i].Data)
      else
        t := H265NalType(nals[i].Data);
      if codec = ckH264 then
        begin
          if (t = 7) and (spsIdx < 0) then spsIdx := i;
          if (t = 8) and (ppsIdx < 0) then ppsIdx := i;
        end
      else
        begin
          if (t = 32) and (vpsIdx < 0) then vpsIdx := i;
          if (t = 33) and (spsIdx < 0) then spsIdx := i;
          if (t = 34) and (ppsIdx < 0) then ppsIdx := i;
        end;
    end;

  if codec = ckH264 then
    begin
      if (spsIdx < 0) or (ppsIdx < 0) then
        begin
          AError := 'H.264 stream has no SPS/PPS before first frame';
          Exit;
        end;
      sps := nals[spsIdx].Data;
      pps := nals[ppsIdx].Data;
      if not ParseH264SPS(sps, AWidth, AHeight, profile, compat, level) then
        begin
          AError := 'failed to parse H.264 SPS for width/height';
          Exit;
        end;
      ACodecPrivate := BuildAVCC(sps, pps);
      if Length(ACodecPrivate) = 0 then
        begin
          AError := 'failed to build avcC configuration';
          Exit;
        end;
    end
  else
    begin
      if (vpsIdx < 0) or (spsIdx < 0) or (ppsIdx < 0) then
        begin
          AError := 'H.265 stream has no VPS/SPS/PPS before first frame';
          Exit;
        end;
      vps := nals[vpsIdx].Data;
      sps := nals[spsIdx].Data;
      pps := nals[ppsIdx].Data;
      if not ParseH265SPS(sps, AWidth, AHeight, chroma, lumaM8, chromaM8,
        h265Profile, h265Compat, h265Constraint, h265Level) then
        begin
          AError := 'failed to parse H.265 SPS for width/height/profile';
          Exit;
        end;
      if chroma <> 1 then
        begin
          AError := 'H.265 container writer currently expects 4:2:0 input';
          Exit;
        end;
      ACodecPrivate := BuildHEVCC(vps, sps, pps);
      if Length(ACodecPrivate) = 0 then
        begin
          AError := 'failed to build hvcC configuration';
          Exit;
        end;
    end;

  { Second pass: split access units and pack VCL NALs as length-prefixed
    samples. Parameter sets and other non-VCL NALs are kept out of samples;
    they live in avcC/hvcC. }
  SetLength(AFrames, 0);
  frameCount := 0;
  ClearCur;
  for i := 0 to Length(nals) - 1 do
    begin
      if codec = ckH264 then
        t := H264NalType(nals[i].Data)
      else
        t := H265NalType(nals[i].Data);
      if codec = ckH264 then
        begin
          if t in [1..5] then
            begin
              if hasVCL and IsFirstSliceNal(nals[i].Data, codec) then
                FlushAU;
              AddCur(nals[i]);
              hasVCL := True;
            end
          else if t in [6, 7, 8, 9] then
            begin
              if hasVCL then
                FlushAU;
              { Parameter sets/SEI belong to the next access unit; not added
                to packed VCL samples, but they can separate access units. }
            end;
        end
      else
        begin
          if t < 32 then
            begin
              if hasVCL and IsFirstSliceNal(nals[i].Data, codec) then
                FlushAU;
              AddCur(nals[i]);
              hasVCL := True;
            end
          else if t in [32, 33, 34, 35, 39] then
            begin
              if hasVCL then
                FlushAU;
            end;
        end;
    end;
  FlushAU;
  if frameCount = 0 then
    begin
      AError := 'no VCL access units found in video stream';
      Exit;
    end;
  Result := True;
end;

function GetCodecPrivateParamNals(ACodec: TCodecKind;
  const ACodecPrivate: TBytes; out ANals: TAnnexBNalArray;
  out ANalLengthSize: Integer): Boolean;
var
  spsList, ppsList: TBytesArray;
  i, count: Integer;
begin
  Result := False;
  ANals := nil;
  ANalLengthSize := 4;
  if ACodec = ckH264 then
    begin
      if not ParseAVCC(ACodecPrivate, spsList, ppsList, ANalLengthSize) then
        Exit;
      count := 0;
      for i := 0 to Length(spsList) - 1 do
        begin
          SetLength(ANals, count + 1);
          ANals[count].Data := spsList[i];
          ANals[count].NalType := H264NalType(spsList[i]);
          ANals[count].RefIdc := 0;
          Inc(count);
        end;
      for i := 0 to Length(ppsList) - 1 do
        begin
          SetLength(ANals, count + 1);
          ANals[count].Data := ppsList[i];
          ANals[count].NalType := H264NalType(ppsList[i]);
          ANals[count].RefIdc := 0;
          Inc(count);
        end;
      Result := count > 0;
    end
  else if ACodec = ckH265 then
    begin
      Result := ParseHEVCC(ACodecPrivate, ANals, ANalLengthSize);
    end;
end;

procedure AppendStartCode(ADst: TByteBuffer);
const
  SC: array[0..3] of Byte = (0, 0, 0, 1);
begin
  ADst.AddRaw(SC[0], 4);
end;

function ReadSampleNalSize(ASample: PByte; AOffset, ANalLengthSize: Integer): Integer;
var
  p: PByte;
begin
  p := PByte(PByte(ASample) + AOffset);
  case ANalLengthSize of
    1: Result := p^;
    2: Result := (Integer(p^) shl 8) or Integer(PByte(PByte(p) + 1)^);
    3: Result := (Integer(p^) shl 16) or
      (Integer(PByte(PByte(p) + 1)^) shl 8) or
      Integer(PByte(PByte(p) + 2)^);
  else
    Result := (Integer(p^) shl 24) or
      (Integer(PByte(PByte(p) + 1)^) shl 16) or
      (Integer(PByte(PByte(p) + 2)^) shl 8) or
      Integer(PByte(PByte(p) + 3)^);
  end;
end;

function AppendCodecPrivateAnnexB(var ADst: TByteBuffer; ACodec: TCodecKind;
  const ACodecPrivate: TBytes; out ANalLengthSize: Integer): Boolean;
var
  nals: TAnnexBNalArray;
  i: Integer;
begin
  Result := False;
  ANalLengthSize := 4;
  if ADst = nil then
    Exit;
  if not GetCodecPrivateParamNals(ACodec, ACodecPrivate, nals, ANalLengthSize) then
    Exit;
  for i := 0 to Length(nals) - 1 do
    begin
      AppendStartCode(ADst);
      ADst.AddMemory(@nals[i].Data[0], Length(nals[i].Data));
    end;
  Result := True;
end;

function AppendSampleAnnexB(var ADst: TByteBuffer; const ASample: PByte;
  ASampleSize: Int64; ANalLengthSize: Integer): Boolean;
var
  p, len: Int64;
begin
  Result := False;
  if (ADst = nil) or (ANalLengthSize < 1) or (ANalLengthSize > 4) then
    Exit;
  if ASampleSize < 0 then
    Exit;
  p := 0;
  while p + ANalLengthSize <= ASampleSize do
    begin
      if ASample = nil then
        Exit;
      len := ReadSampleNalSize(ASample, Integer(p), ANalLengthSize);
      Inc(p, ANalLengthSize);
      if len <= 0 then
        Continue;
      if p + len > ASampleSize then
        Exit;
      AppendStartCode(ADst);
      ADst.AddMemory(PByte(PByte(ASample) + p), len);
      Inc(p, len);
    end;
  Result := p = ASampleSize;
end;

function ParseMP3Header(const AHeader: TBytes; out ASampleRate, AChannels,
  ABitrateKbps, AFrameBytes: Integer): Boolean;
const
  Bitrates: array[0..15] of Integer =
    (0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0);
  SampleRates: array[0..2] of Integer = (44100, 48000, 32000);
var
  b0, b1, b2, b3, ver, layer, brIdx, srIdx, pad, chMode: Integer;
begin
  Result := False;
  ASampleRate := 0;
  AChannels := 0;
  ABitrateKbps := 0;
  AFrameBytes := 0;
  if Length(AHeader) < 4 then
    Exit;
  b0 := AHeader[0];
  b1 := AHeader[1];
  b2 := AHeader[2];
  b3 := AHeader[3];
  if (b0 <> $FF) or ((b1 and $E0) <> $E0) then
    Exit;
  ver := (b1 shr 3) and 3;
  layer := (b1 shr 1) and 3;
  brIdx := (b2 shr 4) and 15;
  srIdx := (b2 shr 2) and 3;
  pad := (b2 shr 1) and 1;
  chMode := (b3 shr 6) and 3;
  if (ver <> 3) or (layer <> 1) then
    Exit;
  if (brIdx = 0) or (brIdx = 15) or (srIdx > 2) then
    Exit;
  ASampleRate := SampleRates[srIdx];
  ABitrateKbps := Bitrates[brIdx];
  if chMode = 3 then
    AChannels := 1
  else
    AChannels := 2;
  AFrameBytes := (144 * ABitrateKbps * 1000) div ASampleRate + pad;
  Result := (AFrameBytes >= 4) and (ABitrateKbps > 0) and (ASampleRate > 0);
end;

function ParseMP3Frames(const AData: TBytes; out AFrames: TBytesArray;
  out AInfo: TMP3Info): Boolean;
var
  p, n, sz, id3Size, sr, ch, br, frameLen, frameCount, firstSr, firstCh: Integer;
begin
  Result := False;
  AFrames := nil;
  FillChar(AInfo, SizeOf(AInfo), 0);
  n := Length(AData);
  if n < 4 then
    Exit;
  p := 0;
  if (n >= 10) and (AData[0] = $49) and (AData[1] = $44) and (AData[2] = $33) then
    begin
      sz := ((LongWord(AData[6]) and $7F) shl 21) or
        ((LongWord(AData[7]) and $7F) shl 14) or
        ((LongWord(AData[8]) and $7F) shl 7) or
        (LongWord(AData[9]) and $7F);
      p := 10 + Integer(sz);
      if p >= n then
        Exit;
    end;
  firstSr := 0;
  firstCh := 0;
  frameCount := 0;
  while p + 4 <= n do
    begin
      if (AData[p] = $54) and (p + 3 < n) and (AData[p + 1] = $41) and
        (AData[p + 2] = $47) then
        Break; { trailing ID3v1 tag }
      if not ParseMP3Header(BytesCopy(AData, p, 4), sr, ch, br, frameLen) then
        begin
          if frameCount > 0 then
            Break
          else
            Exit;
        end;
      if p + frameLen > n then
        Break;
      if frameCount = 0 then
        begin
          firstSr := sr;
          firstCh := ch;
          AInfo.BitrateKbps := br;
        end
      else if (sr <> firstSr) or (ch <> firstCh) then
        Exit;
      SetLength(AFrames, frameCount + 1);
      AFrames[frameCount] := BytesCopy(AData, p, frameLen);
      Inc(frameCount);
      Inc(p, frameLen);
    end;
  if frameCount = 0 then
    Exit;
  AInfo.Valid := True;
  AInfo.SampleRate := firstSr;
  AInfo.Channels := firstCh;
  AInfo.FrameCount := frameCount;
  Result := True;
end;

function ParseMP3Stream(AStream: TCore_Stream; out AFrames: TBytesArray;
  out AInfo: TMP3Info; out AError: string): Boolean;
var
  data: TBytes;
  size: Int64;
begin
  Result := False;
  AFrames := nil;
  FillChar(AInfo, SizeOf(AInfo), 0);
  AError := '';
  if AStream = nil then
    begin
      AError := 'MP3 stream is nil';
      Exit;
    end;
  size := AStream.Size;
  if (size <= 0) or (size > High(Integer)) then
    begin
      AError := 'MP3 stream is empty or too large for the in-memory scanner';
      Exit;
    end;
  AStream.Position := 0;
  if not StreamReadBytes(AStream, size, data) then
    begin
      AError := 'failed to read MP3 stream';
      Exit;
    end;
  if not ParseMP3Frames(data, AFrames, AInfo) then
    begin
      AError := 'no valid MPEG-1 Layer III frames found';
      Exit;
    end;
  Result := True;
end;

function ParseMP3File(const AFileName: string; out AFrames: TBytesArray;
  out AInfo: TMP3Info; out AError: string): Boolean;
var
  fs: TCore_FileStream;
begin
  Result := False;
  AFrames := nil;
  FillChar(AInfo, SizeOf(AInfo), 0);
  AError := '';
  if not FileExists(AFileName) then
    begin
      AError := 'MP3 file not found: ' + AFileName;
      Exit;
    end;
  try
    fs := TCore_FileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
    try
      Result := ParseMP3Stream(fs, AFrames, AInfo, AError);
    finally
      fs.Free;
    end;
  except
    on E: Core_Exception do
      begin
        AError := 'failed to open MP3 file: ' + E.Message;
        Result := False;
      end;
  end;
end;

{ -------------------------------------------------------------------------- }
{ Codec class hierarchy implementation                                        }
{ -------------------------------------------------------------------------- }

procedure AppendCodecBox(ADst: TByteBuffer; const AFourCC: string;
  APayload: TByteBuffer);
var
  sz: LongWord;
begin
  if APayload = nil then
    sz := 8
  else
    sz := LongWord(8 + APayload.Size);
  ADst.AddUInt32(sz);
  ADst.AddFourCC(AFourCC);
  if (APayload <> nil) and (APayload.Size > 0) then
    ADst.AddBuffer(APayload);
end;

procedure AppendMp3EsdsBox(ADst: TByteBuffer; ABitrateKbps: Integer);
var
  esd, decCfg, payload: TByteBuffer;
  rate: LongWord;

  procedure AddDescLen(B: TByteBuffer; ALen: Integer);
  begin
    B.AddByte(Byte($80 or ((ALen shr 21) and $7F)));
    B.AddByte(Byte($80 or ((ALen shr 14) and $7F)));
    B.AddByte(Byte($80 or ((ALen shr 7) and $7F)));
    B.AddByte(Byte(ALen and $7F));
  end;

begin
  esd := TByteBuffer.Create;
  decCfg := TByteBuffer.Create;
  payload := TByteBuffer.Create;
  try
    if ABitrateKbps <= 0 then
      rate := 128000
    else
      rate := LongWord(ABitrateKbps) * 1000;
    decCfg.AddByte($6B); { objectTypeIndication: MPEG-1 audio }
    decCfg.AddByte($15); { streamType=5 (audio) << 2 | reserved=1 }
    decCfg.AddUInt24(0); { bufferSizeDB }
    decCfg.AddUInt32(rate); { maxBitrate }
    decCfg.AddUInt32(rate); { avgBitrate }

    esd.AddUInt16(1); { ES_ID }
    esd.AddByte(0); { flags }
    esd.AddByte($04);
    AddDescLen(esd, decCfg.Size);
    esd.AddBuffer(decCfg);
    esd.AddByte($06);
    AddDescLen(esd, 1);
    esd.AddByte($02);

    payload.AddUInt32(0); { version/flags }
    payload.AddByte($03);
    AddDescLen(payload, esd.Size);
    payload.AddBuffer(esd);
    AppendCodecBox(ADst, 'esds', payload);
  finally
    esd.Free;
    decCfg.Free;
    payload.Free;
  end;
end;

procedure BuildVisualSampleEntry(ADst: TByteBuffer; AWidth, AHeight: Integer;
  const AConfigBoxFourCC: string; const ACodecPrivate: TBytes);
var
  cfg: TByteBuffer;
begin
  ADst.AddZeros(6);
  ADst.AddUInt16(1); { data_reference_index }
  ADst.AddZeros(16);
  ADst.AddUInt16(Word(AWidth));
  ADst.AddUInt16(Word(AHeight));
  ADst.AddUInt32($00480000); { horizresolution 72 dpi }
  ADst.AddUInt32($00480000); { vertresolution 72 dpi }
  ADst.AddUInt32(0);
  ADst.AddUInt16(1); { frame_count }
  ADst.AddZeros(32); { compressorname }
  ADst.AddUInt16($0018); { depth }
  ADst.AddUInt16($FFFF); { pre_defined = -1 }
  cfg := TByteBuffer.Create;
  try
    cfg.AddBytes(ACodecPrivate);
    AppendCodecBox(ADst, AConfigBoxFourCC, cfg);
  finally
    cfg.Free;
  end;
end;

procedure AppendAudioSampleEntryHeader(ADst: TByteBuffer;
  ASampleRate, AChannels: Integer);
var
  sr: LongWord;
begin
  ADst.AddZeros(6);
  ADst.AddUInt16(1); { data_reference_index }
  ADst.AddZeros(8);  { version/revision/vendor = 0 }
  ADst.AddUInt16(Word(AChannels));
  ADst.AddUInt16(16); { samplesize = 16 bits }
  ADst.AddUInt16(0);  { pre_defined }
  ADst.AddUInt16(0);  { reserved }
  if ASampleRate > 0 then
    begin
      if ASampleRate > $FFFF then sr := 0 else sr := LongWord(ASampleRate);
    end
  else
    sr := 0;
  ADst.AddUInt32(sr shl 16); { samplerate as 16.16 fixed }
end;

procedure AppendAudioEsdsBox(ADst: TByteBuffer; AObjectTypeIndication: Byte;
  ABitrateKbps: Integer; const AASC: TBytes);
var
  esd, decCfg, payload: TByteBuffer;
  rate: LongWord;

  procedure AddDescLen(B: TByteBuffer; ALen: Integer);
  begin
    B.AddByte(Byte($80 or ((ALen shr 21) and $7F)));
    B.AddByte(Byte($80 or ((ALen shr 14) and $7F)));
    B.AddByte(Byte($80 or ((ALen shr 7) and $7F)));
    B.AddByte(Byte(ALen and $7F));
  end;

begin
  esd := TByteBuffer.Create;
  decCfg := TByteBuffer.Create;
  payload := TByteBuffer.Create;
  try
    if ABitrateKbps <= 0 then rate := 128000
    else rate := LongWord(ABitrateKbps) * 1000;
    decCfg.AddByte(AObjectTypeIndication);
    decCfg.AddByte($15); { streamType=5 (audio) << 2 | reserved=1 }
    decCfg.AddUInt24(0);
    decCfg.AddUInt32(rate);
    decCfg.AddUInt32(rate);
    if Length(AASC) > 0 then
      begin
        decCfg.AddByte($05); { DecoderSpecificInfo }
        AddDescLen(decCfg, Length(AASC));
        decCfg.AddBytes(AASC);
      end;

    esd.AddUInt16(1); { ES_ID }
    esd.AddByte(0);
    esd.AddByte($04);
    AddDescLen(esd, decCfg.Size);
    esd.AddBuffer(decCfg);
    esd.AddByte($06);
    AddDescLen(esd, 1);
    esd.AddByte($02);

    payload.AddUInt32(0);
    payload.AddByte($03);
    AddDescLen(payload, esd.Size);
    payload.AddBuffer(esd);
    AppendCodecBox(ADst, 'esds', payload);
  finally
    esd.Free;
    decCfg.Free;
    payload.Free;
  end;
end;

procedure AppendRawCodecBox(ADst: TByteBuffer; const AFourCC: string;
  const APayload: TBytes);
var
  b: TByteBuffer;
begin
  b := TByteBuffer.Create;
  try
    if Length(APayload) > 0 then b.AddBytes(APayload);
    AppendCodecBox(ADst, AFourCC, b);
  finally
    b.Free;
  end;
end;

class function TContainerCodec.DisplayName: string;
begin
  Result := CodecKindName(Kind);
end;

class function TContainerCodec.MatchesMp4Entry(const AEntry: string): Boolean;
begin
  Result := SameText(AEntry, Mp4SampleEntryFourCC);
end;

class function TContainerCodec.ConfigBoxFourCC: string;
begin
  Result := '';
end;

class function TContainerCodec.RequiresCodecPrivate: Boolean;
begin
  Result := True;
end;

class function TContainerCodec.DecodeMp4ConfigBox(const ABoxType: string;
  const ABoxData: TBytes; out ACodecPrivate: TBytes): Boolean;
var
  cfg: string;
begin
  ACodecPrivate := nil;
  cfg := ConfigBoxFourCC;
  if (cfg <> '') and SameText(ABoxType, cfg) and (Length(ABoxData) > 0) then
    begin
      ACodecPrivate := BytesCopy(ABoxData, 0, Length(ABoxData));
      Result := True;
    end
  else
    Result := False;
end;

class function TContainerCodec.MkvCodecDelayNs(
  const ACodecPrivate: TBytes): UInt64;
begin
  Result := 0;
end;

class function TContainerCodec.MkvSeekPreRollNs(
  const ACodecPrivate: TBytes): UInt64;
begin
  Result := 0;
end;

class function TContainerAudioCodec.AudioFrameDurationTicksForPrivate(
  ASampleRate: Integer; const ACodecPrivate: TBytes): Int64;
begin
  if ASampleRate <= 0 then ASampleRate := 48000;
  Result := AudioFrameDurationTicks(ASampleRate);
end;

class function TContainerAudioCodec.ParseRawStreamEx(const AData: TBytes;
  out ASamples: TBytesArray; out ADurations: TArray<Integer>;
  out AInfo: TContainerAudioStreamInfo; out AError: string): Boolean;
var
  i, dur: Integer;
begin
  ADurations := nil;
  Result := ParseRawStream(AData, ASamples, AInfo, AError);
  if not Result then Exit;
  SetLength(ADurations, Length(ASamples));
  dur := AInfo.FrameSamples;
  if dur <= 0 then dur := Integer(AudioFrameDurationTicksForPrivate(AInfo.SampleRate, AInfo.CodecPrivate));
  for i := 0 to High(ADurations) do
    ADurations[i] := dur;
end;

class function TContainerAudioCodec.ValidateAudioParameters(ASampleRate,
  AChannels, ABitrateKbps: Integer; const ACodecPrivate: TBytes;
  out AError: string): Boolean;
begin
  AError := '';
  if (ASampleRate <= 0) or (AChannels < 1) or (AChannels > 8) then
    begin
      AError := 'invalid audio track parameters';
      Exit(False);
    end;
  if RequiresCodecPrivate and (Length(ACodecPrivate) = 0) then
    begin
      AError := 'audio codec private data is required';
      Exit(False);
    end;
  if ABitrateKbps < 0 then
    begin
      AError := 'invalid audio bitrate';
      Exit(False);
    end;
  Result := True;
end;

class function TContainerAudioCodec.ParseRawStream(const AData: TBytes;
  out ASamples: TBytesArray; out AInfo: TContainerAudioStreamInfo;
  out AError: string): Boolean;
begin
  ASamples := nil;
  FillChar(AInfo, SizeOf(AInfo), 0);
  AError := 'raw stream parsing is not implemented for this audio codec';
  Result := False;
end;

{ TH264VideoCodec }

class function TH264VideoCodec.Kind: TCodecKind;
begin
  Result := ckH264;
end;

class function TH264VideoCodec.TrackKind: TTrackKind;
begin
  Result := tkVideo;
end;

class function TH264VideoCodec.MkvCodecID: string;
begin
  Result := 'V_MPEG4/ISO/AVC';
end;

class function TH264VideoCodec.Mp4SampleEntryFourCC: string;
begin
  Result := 'avc1';
end;

class function TH264VideoCodec.MatchesMp4Entry(const AEntry: string): Boolean;
begin
  Result := SameText(AEntry, 'avc1') or SameText(AEntry, 'avc3');
end;

class function TH264VideoCodec.ConfigBoxFourCC: string;
begin
  Result := 'avcC';
end;

class function TH264VideoCodec.BuildMP4SampleEntry(AWidth, AHeight,
  ASampleRate, AChannels, ABitrateKbps: Integer;
  const ACodecPrivate: TBytes): TBytes;
var
  b: TByteBuffer;
begin
  b := TByteBuffer.Create;
  try
    BuildVisualSampleEntry(b, AWidth, AHeight, ConfigBoxFourCC, ACodecPrivate);
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

class function TH264VideoCodec.ParseRawStream(const AData: TBytes;
  out ACodecPrivate: TBytes; out AWidth, AHeight: Integer;
  out AFrames: TAnnexBFrameArray; out AError: string): Boolean;
var
  codec: TCodecKind;
begin
  Result := AccessUnitsFromAnnexB(AData, codec, ACodecPrivate, AWidth,
    AHeight, AFrames, AError);
  if Result and (codec <> ckH264) then
    begin
      AError := 'stream is not H.264';
      ACodecPrivate := nil;
      AFrames := nil;
      Result := False;
    end;
end;

class function TH264VideoCodec.GetParamNals(const ACodecPrivate: TBytes;
  out ANals: TAnnexBNalArray; out ANalLengthSize: Integer): Boolean;
begin
  Result := GetCodecPrivateParamNals(ckH264, ACodecPrivate, ANals,
    ANalLengthSize);
end;

{ TH265VideoCodec }

class function TH265VideoCodec.Kind: TCodecKind;
begin
  Result := ckH265;
end;

class function TH265VideoCodec.TrackKind: TTrackKind;
begin
  Result := tkVideo;
end;

class function TH265VideoCodec.MkvCodecID: string;
begin
  Result := 'V_MPEGH/ISO/HEVC';
end;

class function TH265VideoCodec.Mp4SampleEntryFourCC: string;
begin
  Result := 'hvc1';
end;

class function TH265VideoCodec.MatchesMp4Entry(const AEntry: string): Boolean;
begin
  Result := SameText(AEntry, 'hvc1') or SameText(AEntry, 'hev1');
end;

class function TH265VideoCodec.ConfigBoxFourCC: string;
begin
  Result := 'hvcC';
end;

class function TH265VideoCodec.BuildMP4SampleEntry(AWidth, AHeight,
  ASampleRate, AChannels, ABitrateKbps: Integer;
  const ACodecPrivate: TBytes): TBytes;
var
  b: TByteBuffer;
begin
  b := TByteBuffer.Create;
  try
    BuildVisualSampleEntry(b, AWidth, AHeight, ConfigBoxFourCC, ACodecPrivate);
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

class function TH265VideoCodec.ParseRawStream(const AData: TBytes;
  out ACodecPrivate: TBytes; out AWidth, AHeight: Integer;
  out AFrames: TAnnexBFrameArray; out AError: string): Boolean;
var
  codec: TCodecKind;
begin
  Result := AccessUnitsFromAnnexB(AData, codec, ACodecPrivate, AWidth,
    AHeight, AFrames, AError);
  if Result and (codec <> ckH265) then
    begin
      AError := 'stream is not H.265';
      ACodecPrivate := nil;
      AFrames := nil;
      Result := False;
    end;
end;

class function TH265VideoCodec.GetParamNals(const ACodecPrivate: TBytes;
  out ANals: TAnnexBNalArray; out ANalLengthSize: Integer): Boolean;
begin
  Result := GetCodecPrivateParamNals(ckH265, ACodecPrivate, ANals,
    ANalLengthSize);
end;

{ TMP3AudioCodec }

class function TMP3AudioCodec.Kind: TCodecKind;
begin
  Result := ckMP3;
end;

class function TMP3AudioCodec.TrackKind: TTrackKind;
begin
  Result := tkAudio;
end;

class function TMP3AudioCodec.MkvCodecID: string;
begin
  Result := 'A_MPEG/L3';
end;

class function TMP3AudioCodec.Mp4SampleEntryFourCC: string;
begin
  Result := 'mp4a';
end;

class function TMP3AudioCodec.MatchesMp4Entry(const AEntry: string): Boolean;
begin
  Result := SameText(AEntry, 'mp4a') or SameText(AEntry, '.mp3') or
    SameText(AEntry, 'mp3 ') or SameText(AEntry, 'mp3');
end;

class function TMP3AudioCodec.RequiresCodecPrivate: Boolean;
begin
  Result := False;
end;

class function TMP3AudioCodec.AudioFrameDurationTicks(
  ASampleRate: Integer): Int64;
begin
  Result := 1152; { MPEG-1 Layer III granule pair }
end;

class function TMP3AudioCodec.ValidateAudioParameters(ASampleRate,
  AChannels, ABitrateKbps: Integer; const ACodecPrivate: TBytes;
  out AError: string): Boolean;
begin
  AError := '';
  if (ASampleRate <= 0) or (AChannels < 1) or (AChannels > 2) or
    (ABitrateKbps <= 0) or (ABitrateKbps > 320) then
    begin
      AError := 'invalid MP3 audio track parameters';
      Result := False;
      Exit;
    end;
  Result := True;
end;

class function TMP3AudioCodec.BuildMP4SampleEntry(AWidth, AHeight,
  ASampleRate, AChannels, ABitrateKbps: Integer;
  const ACodecPrivate: TBytes): TBytes;
var
  b: TByteBuffer;
  rate: LongWord;
begin
  b := TByteBuffer.Create;
  try
    b.AddZeros(6);
    b.AddUInt16(1); { data_reference_index }
    b.AddZeros(8); { version/revision/vendor }
    b.AddUInt16(Word(AChannels));
    b.AddUInt16(16); { sampleSize }
    b.AddUInt16(0); { pre_defined }
    b.AddUInt16(0); { reserved }
    if ASampleRate > 65535 then
      rate := 0
    else
      rate := LongWord(ASampleRate) shl 16;
    b.AddUInt32(rate);
    AppendMp3EsdsBox(b, ABitrateKbps);
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

class function TMP3AudioCodec.ParseRawStream(const AData: TBytes;
  out ASamples: TBytesArray; out AInfo: TContainerAudioStreamInfo;
  out AError: string): Boolean;
var
  mp3Info: TMP3Info;
begin
  ASamples := nil;
  FillChar(AInfo, SizeOf(AInfo), 0);
  AError := '';
  if not ParseMP3Frames(AData, ASamples, mp3Info) then
    begin
      ASamples := nil;
      AError := 'no valid MPEG-1 Layer III frames found';
      Result := False;
      Exit;
    end;
  AInfo.Valid := True;
  AInfo.Codec := ckMP3;
  AInfo.SampleRate := mp3Info.SampleRate;
  AInfo.Channels := mp3Info.Channels;
  AInfo.BitrateKbps := mp3Info.BitrateKbps;
  AInfo.FrameCount := mp3Info.FrameCount;
  Result := True;
end;

function AACIsADTS(const AData: TBytes; AOffset: Integer): Boolean;
begin
  Result := (AOffset >= 0) and (AOffset + 7 <= Length(AData)) and
    (AData[AOffset] = $FF) and ((AData[AOffset + 1] and $F6) = $F0);
end;

function AACWriteADTSHeader(ASampleRate, AChannels, APayloadBytes: Integer;
  ADst: PByte): Integer;
const
  Rates: array[0..12] of Integer =
    (96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050,
     16000, 12000, 11025, 8000, 7350);
var
  i, idx, frameLen: Integer;
  p: PByte;
begin
  Result := 0;
  if ADst = nil then
    Exit;
  idx := -1;
  for i := 0 to High(Rates) do
    if Rates[i] = ASampleRate then
      begin
        idx := i;
        Break;
      end;
  if (idx < 0) or (AChannels < 1) or (AChannels > 7) then
    Exit;
  frameLen := APayloadBytes + 7;
  if (frameLen < 7) or (frameLen > $1FFF) then
    Exit;
  p := ADst;
  p^ := $FF;
  Inc(p);
  p^ := $F1; { MPEG-4, layer=0, protection_absent=1 }
  Inc(p);
  p^ := Byte((1 shl 6) or ((idx and $F) shl 2) or ((AChannels shr 2) and 1));
  Inc(p);
  p^ := Byte(((AChannels and 3) shl 6) or ((frameLen shr 11) and 3));
  Inc(p);
  p^ := Byte((frameLen shr 3) and $FF);
  Inc(p);
  p^ := Byte(((frameLen and 7) shl 5) or $1F); { buffer fullness 0x7FF }
  Inc(p);
  p^ := $FC; { fullness low bits + raw_data_blocks=0 }
  Result := 7;
end;

function AACBuildADTSHeader(ASampleRate, AChannels, APayloadBytes: Integer): TBytes;
var
  n: Integer;
begin
  Result := nil;
  SetLength(Result, 7);
  n := AACWriteADTSHeader(ASampleRate, AChannels, APayloadBytes, @Result[0]);
  if n <> 7 then
    Result := nil;
end;

function AACBuildAudioSpecificConfig(ASampleRate, AChannels: Integer;
  out ASC: TBytes; out AError: string): Boolean;
const
  Rates: array[0..12] of Integer =
    (96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050,
     16000, 12000, 11025, 8000, 7350);
var
  i, idx: Integer;
begin
  ASC := nil;
  AError := '';
  idx := -1;
  for i := 0 to High(Rates) do
    if Rates[i] = ASampleRate then
      begin
        idx := i;
        Break;
      end;
  if idx < 0 then
    begin
      AError := Format('unsupported AAC sample rate %d', [ASampleRate]);
      Exit(False);
    end;
  if (AChannels < 1) or (AChannels > 7) then
    begin
      AError := Format('unsupported AAC channel count %d', [AChannels]);
      Exit(False);
    end;
  SetLength(ASC, 2);
  { audioObjectType=2 (AAC LC), 5 bits; freqIndex 4 bits; channelConfig 4 bits }
  ASC[0] := Byte((2 shl 3) or ((idx shr 1) and $F));
  ASC[1] := Byte(((idx and 1) shl 7) or ((AChannels and $F) shl 3));
  Result := True;
end;

function OpusBuildOpusHead(AChannels, AInputSampleRate,
  APreSkip: Integer): TBytes;
const
  Magic: array[0..7] of AnsiChar = 'OpusHead';
var
  rate: LongWord;
begin
  SetLength(Result, 19);
  CopyPtr(@Magic[0], @Result[0], 8);
  Result[8] := 1; { version }
  Result[9] := Byte(AChannels);
  Result[10] := Byte(APreSkip and $FF);
  Result[11] := Byte((APreSkip shr 8) and $FF);
  if AInputSampleRate <= 0 then AInputSampleRate := 48000;
  rate := LongWord(AInputSampleRate);
  Result[12] := Byte(rate and $FF);
  Result[13] := Byte((rate shr 8) and $FF);
  Result[14] := Byte((rate shr 16) and $FF);
  Result[15] := Byte((rate shr 24) and $FF);
  Result[16] := 0; { output gain LE low }
  Result[17] := 0;
  Result[18] := 0; { channel mapping family 0 }
end;

function OpusParseOpusHead(const AData: TBytes; out AChannels,
  AInputSampleRate, APreSkip: Integer): Boolean;
begin
  AChannels := 0;
  AInputSampleRate := 0;
  APreSkip := 0;
  Result := False;
  if Length(AData) < 19 then
    Exit;
  if not ((AData[0] = Ord('O')) and (AData[1] = Ord('p')) and
    (AData[2] = Ord('u')) and (AData[3] = Ord('s')) and
    (AData[4] = Ord('H')) and (AData[5] = Ord('e')) and
    (AData[6] = Ord('a')) and (AData[7] = Ord('d'))) then
    Exit;
  AChannels := AData[9];
  APreSkip := Integer(AData[10]) or (Integer(AData[11]) shl 8);
  AInputSampleRate := Integer(AData[12]) or (Integer(AData[13]) shl 8) or
    (Integer(AData[14]) shl 16) or (Integer(AData[15]) shl 24);
  Result := (AChannels >= 1) and (AChannels <= 2);
end;

function OpusPacketDurationSamples48(const APacket: TBytes;
  out AError: string): Integer;
var
  toc, config, code, frames, perFrame: Integer;
begin
  Result := 0;
  AError := '';
  if Length(APacket) < 1 then
    begin
      AError := 'empty Opus packet';
      Exit;
    end;
  toc := APacket[0];
  config := toc shr 3;
  code := toc and 3;
  if config < 12 then
    case (config and 3) of
      0: perFrame := 480;
      1: perFrame := 960;
      2: perFrame := 1920;
    else
      perFrame := 2880;
    end
  else if config < 16 then
    if (config and 1) = 0 then
      perFrame := 480
    else
      perFrame := 960
  else
    case (config and 3) of
      0: perFrame := 120;
      1: perFrame := 240;
      2: perFrame := 480;
    else
      perFrame := 960;
    end;
  case code of
    0: frames := 1;
    1: frames := 2;
    2: frames := 2;
  else
    begin
      if Length(APacket) < 2 then
        begin
          AError := 'Opus code 3 packet missing frame count byte';
          Exit;
        end;
      frames := APacket[1] and $3F;
      if frames < 1 then
        begin
          AError := 'Opus code 3 packet has zero frames';
          Exit;
        end;
    end;
  end;
  Result := perFrame * frames;
end;

function DetectRawAudioCodec(const AData: TBytes): TCodecKind;
var
  hdr: TBytes;
  sr, ch, br, fb, len, pktSamples: Integer;
  pkt: TBytes;
  err: string;
begin
  Result := ckUnknown;
  if Length(AData) >= 4 then
    begin
      if (AData[0] = Ord('f')) and (AData[1] = Ord('L')) and
        (AData[2] = Ord('a')) and (AData[3] = Ord('C')) then
        begin
          Result := ckFLAC;
          Exit;
        end;
      if (AData[0] = Ord('O')) and (AData[1] = Ord('p')) and
        (AData[2] = Ord('u')) and (AData[3] = Ord('s')) then
        begin
          Result := ckOpus;
          Exit;
        end;
    end;
  if AACIsADTS(AData, 0) then
    begin
      Result := ckAAC;
      Exit;
    end;
  hdr := BytesCopy(AData, 0, 4);
  if (Length(hdr) = 4) and ParseMP3Header(hdr, sr, ch, br, fb) then
    begin
      Result := ckMP3;
      Exit;
    end;
  { Native Opus packet stream used by the Opus demos: uint32 LE length +
    Opus packet. Probe one packet's TOC duration so random files do not match. }
  if Length(AData) >= 5 then
    begin
      len := Integer(AData[0]) or (Integer(AData[1]) shl 8) or
        (Integer(AData[2]) shl 16) or (Integer(AData[3]) shl 24);
      if (len > 0) and (4 + len <= Length(AData)) and (len <= 1275) then
        begin
          pkt := BytesCopy(AData, 4, len);
          pktSamples := OpusPacketDurationSamples48(pkt, err);
          if pktSamples > 0 then
            begin
              Result := ckOpus;
              Exit;
            end;
        end;
    end;
end;

{ AAC }

class function TAACAudioCodec.Kind: TCodecKind;
begin
  Result := ckAAC;
end;

class function TAACAudioCodec.TrackKind: TTrackKind;
begin
  Result := tkAudio;
end;

class function TAACAudioCodec.MkvCodecID: string;
begin
  Result := 'A_AAC';
end;

class function TAACAudioCodec.Mp4SampleEntryFourCC: string;
begin
  Result := 'mp4a';
end;

class function TAACAudioCodec.MatchesMp4Entry(const AEntry: string): Boolean;
begin
  Result := SameText(AEntry, 'mp4a');
end;

class function TAACAudioCodec.RequiresCodecPrivate: Boolean;
begin
  Result := True;
end;

class function TAACAudioCodec.AudioFrameDurationTicks(
  ASampleRate: Integer): Int64;
begin
  Result := 1024;
end;

class function TAACAudioCodec.ValidateAudioParameters(ASampleRate, AChannels,
  ABitrateKbps: Integer; const ACodecPrivate: TBytes;
  out AError: string): Boolean;
var
  objType, freqIdx, chCfg: Integer;
begin
  AError := '';
  if (ASampleRate <= 0) or (AChannels < 1) or (AChannels > 7) then
    begin
      AError := 'invalid AAC sample rate or channel count';
      Exit(False);
    end;
  if (ABitrateKbps < 0) or (ABitrateKbps > 1536) then
    begin
      AError := 'invalid AAC bitrate';
      Exit(False);
    end;
  if Length(ACodecPrivate) < 2 then
    begin
      AError := 'AAC AudioSpecificConfig is required';
      Exit(False);
    end;
  objType := (ACodecPrivate[0] shr 3) and $1F;
  freqIdx := ((ACodecPrivate[0] and 7) shl 1) or ((ACodecPrivate[1] shr 7) and 1);
  chCfg := (ACodecPrivate[1] shr 3) and $F;
  if objType <> 2 then
    begin
      AError := Format('unsupported AAC object type %d (only AAC LC = 2)', [objType]);
      Exit(False);
    end;
  if freqIdx > 12 then
    begin
      AError := 'AAC AudioSpecificConfig has invalid sample rate index';
      Exit(False);
    end;
  if (chCfg < 1) or (chCfg > 7) or (chCfg <> AChannels) then
    begin
      AError := 'AAC AudioSpecificConfig channel configuration does not match track';
      Exit(False);
    end;
  Result := True;
end;

class function TAACAudioCodec.BuildMP4SampleEntry(AWidth, AHeight,
  ASampleRate, AChannels, ABitrateKbps: Integer;
  const ACodecPrivate: TBytes): TBytes;
var
  b: TByteBuffer;
begin
  b := TByteBuffer.Create;
  try
    AppendAudioSampleEntryHeader(b, ASampleRate, AChannels);
    AppendAudioEsdsBox(b, $40, ABitrateKbps, ACodecPrivate);
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

class function TAACAudioCodec.ParseRawStream(const AData: TBytes;
  out ASamples: TBytesArray; out AInfo: TContainerAudioStreamInfo;
  out AError: string): Boolean;
const
  Rates: array[0..12] of Integer =
    (96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050,
     16000, 12000, 11025, 8000, 7350);
var
  p, n, protection, profile, srIdx, chCfg, frameLen, hdrLen, payloadLen,
    rawBlocks, sr, ch, count: Integer;
  totalBytes: Int64;
  asc: TBytes;
  sample: TBytes;
begin
  Result := False;
  ASamples := nil;
  FillChar(AInfo, SizeOf(AInfo), 0);
  AError := '';
  n := Length(AData);
  if n < 7 then
    begin
      AError := 'AAC raw stream is empty or too short';
      Exit;
    end;
  p := 0;
  srIdx := -1;
  chCfg := 0;
  count := 0;
  totalBytes := 0;
  SetLength(ASamples, 0);
  while p < n do
    begin
      if p + 7 > n then
        begin
          AError := Format('truncated ADTS header at byte %d', [p]);
          Exit;
        end;
      if not AACIsADTS(AData, p) then
        begin
          AError := Format('invalid ADTS sync at byte %d', [p]);
          Exit;
        end;
      protection := AData[p + 1] and 1;
      profile := (AData[p + 2] shr 6) and 3;
      if profile <> 1 then
        begin
          AError := Format('unsupported ADTS profile %d (only AAC LC)', [profile]);
          Exit;
        end;
      if srIdx < 0 then
        srIdx := (AData[p + 2] shr 2) and $F;
      if chCfg = 0 then
        chCfg := ((AData[p + 2] and 1) shl 2) or ((AData[p + 3] shr 6) and 3);
      frameLen := (Integer(AData[p + 3] and 3) shl 11) or
        (Integer(AData[p + 4]) shl 3) or ((AData[p + 5] shr 5) and 7);
      if protection = 1 then hdrLen := 7 else hdrLen := 9;
      rawBlocks := (AData[p + 6] and 3) + 1;
      if rawBlocks <> 1 then
        begin
          AError := 'ADTS frames with multiple raw data blocks are not supported';
          Exit;
        end;
      if (frameLen < hdrLen) or (p + frameLen > n) then
        begin
          AError := Format('invalid ADTS frame length %d at byte %d', [frameLen, p]);
          Exit;
        end;
      payloadLen := frameLen - hdrLen;
      if payloadLen <= 0 then
        begin
          AError := 'empty AAC payload';
          Exit;
        end;
      sample := BytesCopy(AData, p + hdrLen, payloadLen);
      if count >= Length(ASamples) then
        SetLength(ASamples, count + 16);
      ASamples[count] := sample;
      Inc(count);
      Inc(totalBytes, frameLen);
      Inc(p, frameLen);
    end;
  if count = 0 then
    begin
      AError := 'AAC stream contains no frames';
      Exit;
    end;
  if (srIdx < 0) or (srIdx > 12) or (chCfg < 1) or (chCfg > 7) then
    begin
      AError := 'ADTS header has invalid sample rate or channel configuration';
      Exit;
    end;
  sr := Rates[srIdx];
  ch := chCfg;
  SetLength(ASamples, count);
  if not AACBuildAudioSpecificConfig(sr, ch, asc, AError) then
    Exit;
  AInfo.Valid := True;
  AInfo.Codec := ckAAC;
  AInfo.SampleRate := sr;
  AInfo.Channels := ch;
  AInfo.BitrateKbps := Round(totalBytes * 8.0 * sr / (count * 1024.0) / 1000.0);
  AInfo.FrameCount := count;
  AInfo.FrameSamples := 1024;
  AInfo.BitsPerSample := 16;
  AInfo.CodecPrivate := asc;
  Result := True;
end;

{ FLAC }

type
  PFLACSplitContext = ^TFLACSplitContext;
  TFLACSplitContext = record
    Decoder: TFLACDecoder;
    Src: PByte;
    SrcLen: Integer;
    Samples: TBytesArray;
    Durations: TArray<Integer>;
    Count: Integer;
    Failed: Boolean;
  end;

function FLACSplitCallback(AUserData: Pointer; APCM: PInt32;
  AFrames, AChannels: Integer): Boolean;
var
  ctx: PFLACSplitContext;
  off, sz, i: Integer;
begin
  Result := True;
  ctx := PFLACSplitContext(AUserData);
  if ctx = nil then
    begin
      Result := False;
      Exit;
    end;
  off := Integer(ctx^.Decoder.LastFrameOffset);
  sz := Integer(ctx^.Decoder.LastFrameSize);
  if (off < 0) or (sz <= 0) or (off + sz > ctx^.SrcLen) then
    begin
      ctx^.Failed := True;
      Result := False;
      Exit;
    end;
  i := ctx^.Count;
  if i >= Length(ctx^.Samples) then
    begin
      SetLength(ctx^.Samples, i + 64);
      SetLength(ctx^.Durations, i + 64);
    end;
  SetLength(ctx^.Samples[i], sz);
  CopyPtr(@ctx^.Src[off], @ctx^.Samples[i][0], sz);
  ctx^.Durations[i] := AFrames;
  ctx^.Count := i + 1;
end;

function BuildFLACCodecPrivate(const AInfo: TFLACStreamInfo): TBytes;
var
  body: TBytes;
begin
  SetLength(Result, 42);
  Result[0] := Ord('f');
  Result[1] := Ord('L');
  Result[2] := Ord('a');
  Result[3] := Ord('C');
  Result[4] := $80; { last-metadata-block flag + STREAMINFO type 0 }
  Result[5] := 0;
  Result[6] := 0;
  Result[7] := 34;
  SetLength(body, 34);
  FLACBuildStreamInfo(AInfo, @body[0]);
  CopyPtr(@body[0], @Result[8], 34);
end;

function ParseFLACCodecPrivate(const ACodecPrivate: TBytes;
  out AInfo: TFLACStreamInfo): Boolean;
var
  body: TBytes;
begin
  Result := False;
  FillChar(AInfo, SizeOf(AInfo), 0);
  if Length(ACodecPrivate) < 42 then
    Exit;
  if not ((ACodecPrivate[0] = Ord('f')) and (ACodecPrivate[1] = Ord('L')) and
    (ACodecPrivate[2] = Ord('a')) and (ACodecPrivate[3] = Ord('C'))) then
    Exit;
  if ((ACodecPrivate[4] and $7F) <> 0) then
    Exit;
  body := BytesCopy(ACodecPrivate, 8, 34);
  if Length(body) <> 34 then
    Exit;
  Result := FLACParseStreamInfo(@body[0], AInfo);
end;

class function TFLACAudioCodec.Kind: TCodecKind;
begin
  Result := ckFLAC;
end;

class function TFLACAudioCodec.TrackKind: TTrackKind;
begin
  Result := tkAudio;
end;

class function TFLACAudioCodec.MkvCodecID: string;
begin
  Result := 'A_FLAC';
end;

class function TFLACAudioCodec.Mp4SampleEntryFourCC: string;
begin
  Result := 'fLaC';
end;

class function TFLACAudioCodec.MatchesMp4Entry(const AEntry: string): Boolean;
begin
  Result := SameText(AEntry, 'fLaC') or SameText(AEntry, 'flac');
end;

class function TFLACAudioCodec.ConfigBoxFourCC: string;
begin
  Result := 'dfLa';
end;

class function TFLACAudioCodec.RequiresCodecPrivate: Boolean;
begin
  Result := True;
end;

class function TFLACAudioCodec.AudioFrameDurationTicks(
  ASampleRate: Integer): Int64;
begin
  Result := 4096;
end;

class function TFLACAudioCodec.AudioFrameDurationTicksForPrivate(
  ASampleRate: Integer; const ACodecPrivate: TBytes): Int64;
var
  info: TFLACStreamInfo;
begin
  if ParseFLACCodecPrivate(ACodecPrivate, info) and (info.MaxBlockSize > 0) then
    Result := info.MaxBlockSize
  else
    Result := AudioFrameDurationTicks(ASampleRate);
end;

class function TFLACAudioCodec.ValidateAudioParameters(ASampleRate, AChannels,
  ABitrateKbps: Integer; const ACodecPrivate: TBytes;
  out AError: string): Boolean;
var
  info: TFLACStreamInfo;
begin
  AError := '';
  if (ASampleRate <= 0) or (ASampleRate > 1048575) or
    (AChannels < 1) or (AChannels > 8) then
    begin
      AError := 'invalid FLAC sample rate or channel count';
      Exit(False);
    end;
  if ABitrateKbps < 0 then
    begin
      AError := 'invalid FLAC bitrate';
      Exit(False);
    end;
  if not ParseFLACCodecPrivate(ACodecPrivate, info) then
    begin
      AError := 'FLAC codec private must be fLaC + STREAMINFO metadata block';
      Exit(False);
    end;
  if (info.SampleRate <> ASampleRate) or (info.Channels <> AChannels) then
    begin
      AError := 'FLAC STREAMINFO format does not match track parameters';
      Exit(False);
    end;
  if (info.BitsPerSample < 4) or (info.BitsPerSample > 32) then
    begin
      AError := 'FLAC STREAMINFO has invalid bits per sample';
      Exit(False);
    end;
  Result := True;
end;

class function TFLACAudioCodec.BuildMP4SampleEntry(AWidth, AHeight,
  ASampleRate, AChannels, ABitrateKbps: Integer;
  const ACodecPrivate: TBytes): TBytes;
var
  b: TByteBuffer;
  payload: TBytes;
  i: Integer;
begin
  b := TByteBuffer.Create;
  try
    AppendAudioSampleEntryHeader(b, ASampleRate, AChannels);
    { dfLa is a FullBox: 4-byte version/flags followed by metadata blocks
      (STREAMINFO block header + body); canonical private already carries
      'fLaC' + the metadata block. }
    SetLength(payload, 4 + (Length(ACodecPrivate) - 4));
    FillChar(payload[0], 4, 0);
    for i := 4 to Length(ACodecPrivate) - 1 do
      payload[i] := ACodecPrivate[i];
    AppendRawCodecBox(b, 'dfLa', payload);
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

class function TFLACAudioCodec.DecodeMp4ConfigBox(const ABoxType: string;
  const ABoxData: TBytes; out ACodecPrivate: TBytes): Boolean;
begin
  ACodecPrivate := nil;
  Result := False;
  if not SameText(ABoxType, 'dfLa') then
    Exit;
  if Length(ABoxData) < 4 + 4 + 34 then
    Exit;
  { strip 4-byte FullBox version/flags and prepend the canonical fLaC marker }
  SetLength(ACodecPrivate, 4 + (Length(ABoxData) - 4));
  ACodecPrivate[0] := Ord('f');
  ACodecPrivate[1] := Ord('L');
  ACodecPrivate[2] := Ord('a');
  ACodecPrivate[3] := Ord('C');
  CopyPtr(@ABoxData[4], @ACodecPrivate[4], Length(ABoxData) - 4);
  Result := True;
end;

class function TFLACAudioCodec.ParseRawStreamEx(const AData: TBytes;
  out ASamples: TBytesArray; out ADurations: TArray<Integer>;
  out AInfo: TContainerAudioStreamInfo; out AError: string): Boolean;
var
  ms: TCore_MemoryStream;
  dec: TFLACDecoder;
  ctx: TFLACSplitContext;
  finfo: TFLACStreamInfo;
  totalSamples: Int64;
  durSec: Double;
begin
  Result := False;
  ASamples := nil;
  ADurations := nil;
  FillChar(AInfo, SizeOf(AInfo), 0);
  AError := '';
  if Length(AData) < 42 then
    begin
      AError := 'FLAC stream is empty or too short';
      Exit;
    end;
  ms := TCore_MemoryStream.Create;
  dec := TFLACDecoder.Create;
  try
    ms.WriteBuffer(AData[0], Length(AData));
    ms.Position := 0;
    dec.VerifyCRC := False;
    dec.VerifyMD5 := False;
    dec.CheckTotals := False;
    dec.CheckContinuity := True;
    dec.StrictPadding := True;
    FillChar(ctx, SizeOf(ctx), 0);
    ctx.Decoder := dec;
    ctx.Src := @AData[0];
    ctx.SrcLen := Length(AData);
    if not dec.DecodeStream(ms, FLACSplitCallback, @ctx, finfo) then
      begin
        AError := 'FLAC parse failed: ' + dec.LastErrorMessage;
        Exit;
      end;
    if ctx.Failed or (ctx.Count = 0) then
      begin
        AError := 'FLAC parser produced no frames';
        Exit;
      end;
    SetLength(ctx.Samples, ctx.Count);
    SetLength(ctx.Durations, ctx.Count);
    ASamples := ctx.Samples;
    ADurations := ctx.Durations;
    AInfo.Valid := True;
    AInfo.Codec := ckFLAC;
    AInfo.SampleRate := finfo.SampleRate;
    AInfo.Channels := finfo.Channels;
    AInfo.BitsPerSample := finfo.BitsPerSample;
    AInfo.FrameCount := ctx.Count;
    AInfo.FrameSamples := ctx.Durations[0];
    AInfo.CodecPrivate := BuildFLACCodecPrivate(finfo);
    totalSamples := finfo.TotalSamples;
    if totalSamples > 0 then
      begin
        durSec := totalSamples / finfo.SampleRate;
        if durSec > 0 then
          AInfo.BitrateKbps := Round(Length(AData) * 8.0 / durSec / 1000.0);
      end;
  finally
    dec.Free;
    ms.Free;
  end;
  Result := True;
end;

class function TFLACAudioCodec.ParseRawStream(const AData: TBytes;
  out ASamples: TBytesArray; out AInfo: TContainerAudioStreamInfo;
  out AError: string): Boolean;
var
  durs: TArray<Integer>;
begin
  Result := ParseRawStreamEx(AData, ASamples, durs, AInfo, AError);
end;

{ Opus }

function ParseOpusZPK(const AData: TBytes; out ASamples: TBytesArray;
  out ADurations: TArray<Integer>; out AChannels: Integer;
  out AError: string): Boolean;
var
  p, n, count, len, samples, firstToc: Integer;
  pkt: TBytes;
begin
  Result := False;
  ASamples := nil;
  ADurations := nil;
  AChannels := 2;
  AError := '';
  n := Length(AData);
  p := 0;
  count := 0;
  firstToc := -1;
  SetLength(ASamples, 0);
  SetLength(ADurations, 0);
  while p < n do
    begin
      if p + 4 > n then
        begin
          AError := Format('truncated Opus length prefix at byte %d', [p]);
          Exit;
        end;
      len := Integer(AData[p]) or (Integer(AData[p + 1]) shl 8) or
        (Integer(AData[p + 2]) shl 16) or (Integer(AData[p + 3]) shl 24);
      Inc(p, 4);
      if (len <= 0) or (p + len > n) then
        begin
          AError := Format('invalid Opus packet length %d at byte %d', [len, p - 4]);
          Exit;
        end;
      pkt := BytesCopy(AData, p, len);
      samples := OpusPacketDurationSamples48(pkt, AError);
      if samples <= 0 then
        Exit;
      if firstToc < 0 then
        firstToc := pkt[0];
      if count >= Length(ASamples) then
        begin
          SetLength(ASamples, count + 64);
          SetLength(ADurations, count + 64);
        end;
      ASamples[count] := pkt;
      ADurations[count] := samples;
      Inc(count);
      Inc(p, len);
    end;
  if count = 0 then
    begin
      AError := 'Opus ZPK stream contains no packets';
      Exit;
    end;
  if (firstToc and 4) <> 0 then AChannels := 2 else AChannels := 1;
  SetLength(ASamples, count);
  SetLength(ADurations, count);
  Result := True;
end;

class function TOpusAudioCodec.Kind: TCodecKind;
begin
  Result := ckOpus;
end;

class function TOpusAudioCodec.TrackKind: TTrackKind;
begin
  Result := tkAudio;
end;

class function TOpusAudioCodec.MkvCodecID: string;
begin
  Result := 'A_OPUS';
end;

class function TOpusAudioCodec.Mp4SampleEntryFourCC: string;
begin
  Result := 'Opus';
end;

class function TOpusAudioCodec.MatchesMp4Entry(const AEntry: string): Boolean;
begin
  Result := SameText(AEntry, 'Opus') or SameText(AEntry, 'opus');
end;

class function TOpusAudioCodec.ConfigBoxFourCC: string;
begin
  Result := 'dOps';
end;

class function TOpusAudioCodec.RequiresCodecPrivate: Boolean;
begin
  Result := True;
end;

class function TOpusAudioCodec.AudioFrameDurationTicks(
  ASampleRate: Integer): Int64;
begin
  Result := 960; { 20 ms at the mandatory 48 kHz Opus clock }
end;

class function TOpusAudioCodec.ValidateAudioParameters(ASampleRate,
  AChannels, ABitrateKbps: Integer; const ACodecPrivate: TBytes;
  out AError: string): Boolean;
var
  ch, inRate, preSkip: Integer;
begin
  AError := '';
  if (ASampleRate <> 48000) then
    begin
      AError := 'Opus in container tracks uses a 48000 Hz timescale';
      Exit(False);
    end;
  if (AChannels < 1) or (AChannels > 2) then
    begin
      AError := 'Opus supports 1 or 2 channels in this library';
      Exit(False);
    end;
  if (ABitrateKbps < 0) or (ABitrateKbps > 512) then
    begin
      AError := 'invalid Opus bitrate';
      Exit(False);
    end;
  if not OpusParseOpusHead(ACodecPrivate, ch, inRate, preSkip) then
    begin
      AError := 'OpusHead codec private is required';
      Exit(False);
    end;
  if ch <> AChannels then
    begin
      AError := 'OpusHead channel count does not match track';
      Exit(False);
    end;
  Result := True;
end;

class function TOpusAudioCodec.BuildMP4SampleEntry(AWidth, AHeight,
  ASampleRate, AChannels, ABitrateKbps: Integer;
  const ACodecPrivate: TBytes): TBytes;
var
  b: TByteBuffer;
  ch, inRate, preSkip, i: Integer;
  payload: TBytes;
  gain: SmallInt;
begin
  b := TByteBuffer.Create;
  try
    AppendAudioSampleEntryHeader(b, 48000, AChannels);
    FillChar(payload, 0, SizeOf(payload));
    SetLength(payload, 11);
    FillChar(payload[0], 11, 0);
    if OpusParseOpusHead(ACodecPrivate, ch, inRate, preSkip) then
      begin
        payload[0] := 0; { dOps version }
        payload[1] := Byte(ch);
        payload[2] := Byte((preSkip shr 8) and $FF);
        payload[3] := Byte(preSkip and $FF);
        payload[4] := Byte((inRate shr 24) and $FF);
        payload[5] := Byte((inRate shr 16) and $FF);
        payload[6] := Byte((inRate shr 8) and $FF);
        payload[7] := Byte(inRate and $FF);
        gain := 0;
        payload[8] := Byte(Word(gain) shr 8);
        payload[9] := Byte(Word(gain) and $FF);
        payload[10] := 0; { channel mapping family 0 }
      end
    else
      begin
        payload[1] := Byte(AChannels);
        payload[4] := $00; payload[5] := $00; payload[6] := $BB; payload[7] := $80;
      end;
    AppendRawCodecBox(b, 'dOps', payload);
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

class function TOpusAudioCodec.DecodeMp4ConfigBox(const ABoxType: string;
  const ABoxData: TBytes; out ACodecPrivate: TBytes): Boolean;
var
  ch, inRate, preSkip: Integer;
  gain: Word;
  head: TBytes;
  i: Integer;
begin
  ACodecPrivate := nil;
  Result := False;
  if not SameText(ABoxType, 'dOps') then
    Exit;
  if Length(ABoxData) < 11 then
    Exit;
  ch := ABoxData[1];
  preSkip := (Integer(ABoxData[2]) shl 8) or Integer(ABoxData[3]);
  inRate := (Integer(ABoxData[4]) shl 24) or (Integer(ABoxData[5]) shl 16) or
    (Integer(ABoxData[6]) shl 8) or Integer(ABoxData[7]);
  gain := (Word(ABoxData[8]) shl 8) or Word(ABoxData[9]);
  head := OpusBuildOpusHead(ch, inRate, preSkip);
  { copy output gain back into canonical OpusHead (little endian) }
  head[16] := Byte(gain and $FF);
  head[17] := Byte((gain shr 8) and $FF);
  head[18] := ABoxData[10];
  ACodecPrivate := head;
  Result := True;
end;

class function TOpusAudioCodec.ParseRawStreamEx(const AData: TBytes;
  out ASamples: TBytesArray; out ADurations: TArray<Integer>;
  out AInfo: TContainerAudioStreamInfo; out AError: string): Boolean;
var
  ch, i: Integer;
  totalBytes: Int64;
  totalSamples: Int64;
begin
  Result := False;
  ASamples := nil;
  ADurations := nil;
  FillChar(AInfo, SizeOf(AInfo), 0);
  AError := '';
  if not ParseOpusZPK(AData, ASamples, ADurations, ch, AError) then
    Exit;
  totalBytes := 0;
  totalSamples := 0;
  for i := 0 to High(ASamples) do
    begin
      Inc(totalBytes, Length(ASamples[i]));
      Inc(totalSamples, ADurations[i]);
    end;
  AInfo.Valid := True;
  AInfo.Codec := ckOpus;
  AInfo.SampleRate := 48000;
  AInfo.Channels := ch;
  AInfo.FrameCount := Length(ASamples);
  AInfo.FrameSamples := ADurations[0];
  AInfo.BitsPerSample := 16;
  AInfo.CodecPrivate := OpusBuildOpusHead(ch, 48000, 0);
  if totalSamples > 0 then
    AInfo.BitrateKbps := Round(totalBytes * 8.0 * 48000.0 / totalSamples / 1000.0);
  Result := True;
end;

class function TOpusAudioCodec.ParseRawStream(const AData: TBytes;
  out ASamples: TBytesArray; out AInfo: TContainerAudioStreamInfo;
  out AError: string): Boolean;
var
  durs: TArray<Integer>;
begin
  Result := ParseRawStreamEx(AData, ASamples, durs, AInfo, AError);
end;

class function TOpusAudioCodec.MkvCodecDelayNs(
  const ACodecPrivate: TBytes): UInt64;
var
  ch, inRate, preSkip: Integer;
begin
  if OpusParseOpusHead(ACodecPrivate, ch, inRate, preSkip) and (preSkip > 0) then
    Result := UInt64(preSkip) * 1000000000 div 48000
  else
    Result := 0;
end;

class function TOpusAudioCodec.MkvSeekPreRollNs(
  const ACodecPrivate: TBytes): UInt64;
begin
  Result := 80000000; { Matroska recommends 80 ms for Opus }
end;

{ Codec registry }

function FindVideoCodec(ACodec: TCodecKind): TContainerVideoCodecClass;
begin
  case ACodec of
    ckH264: Result := TH264VideoCodec;
    ckH265: Result := TH265VideoCodec;
  else
    Result := nil;
  end;
end;

function FindAudioCodec(ACodec: TCodecKind): TContainerAudioCodecClass;
begin
  case ACodec of
    ckMP3: Result := TMP3AudioCodec;
    ckAAC: Result := TAACAudioCodec;
    ckFLAC: Result := TFLACAudioCodec;
    ckOpus: Result := TOpusAudioCodec;
  else
    Result := nil;
  end;
end;

function FindCodecClass(ACodec: TCodecKind): TContainerCodecClass;
begin
  Result := FindVideoCodec(ACodec);
  if Result = nil then
    Result := FindAudioCodec(ACodec);
end;

function FindCodecByMp4Entry(const AEntry: string): TContainerCodecClass;
begin
  if TH264VideoCodec.MatchesMp4Entry(AEntry) then
    Result := TH264VideoCodec
  else if TH265VideoCodec.MatchesMp4Entry(AEntry) then
    Result := TH265VideoCodec
  else if TFLACAudioCodec.MatchesMp4Entry(AEntry) then
    Result := TFLACAudioCodec
  else if TOpusAudioCodec.MatchesMp4Entry(AEntry) then
    Result := TOpusAudioCodec
  else if TMP3AudioCodec.MatchesMp4Entry(AEntry) then
    Result := TMP3AudioCodec
  else
    Result := nil;
end;

function FindCodecByMkvID(const ACodecID: string): TContainerCodecClass;
var
  k: TCodecKind;
  ac: TContainerAudioCodecClass;
begin
  if SameText(ACodecID, TH264VideoCodec.MkvCodecID) then
    Result := TH264VideoCodec
  else if SameText(ACodecID, TH265VideoCodec.MkvCodecID) then
    Result := TH265VideoCodec
  else if SameText(ACodecID, TMP3AudioCodec.MkvCodecID) then
    Result := TMP3AudioCodec
  else if (ACodecID = 'A_AAC') or (Pos('A_AAC/', ACodecID) = 1) then
    Result := TAACAudioCodec
  else if SameText(ACodecID, TFLACAudioCodec.MkvCodecID) then
    Result := TFLACAudioCodec
  else if SameText(ACodecID, TOpusAudioCodec.MkvCodecID) then
    Result := TOpusAudioCodec
  else
    begin
      k := CodecKindFromCodecID(ACodecID);
      ac := FindAudioCodec(k);
      if ac <> nil then Result := ac else Result := nil;
    end;
end;

end.
