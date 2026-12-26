unit MediaKit.Container.Types;

{ Shared types and byte/bit helpers for the Z.Container library.

  This unit has no dependency on the H.264/H.265/MP3 codecs: container code
  only moves already encoded samples, so both Delphi and FPC builds stay light
  and can be linked independently. }

{$DEFINE FPC_DELPHI_MODE}
{$I ..\dep\Z.Define.inc}
{$POINTERMATH ON}

interface

uses
  SysUtils, Classes, Math, Z.Core;

type
  TContainerFormat = (cfMP4, cfMKV, cfFLAC);
  TTrackKind = (tkVideo, tkAudio);
  TCodecKind = (ckUnknown, ckH264, ckH265, ckMP3, ckAAC, ckFLAC, ckOpus, ckGIF);
  TCodecSet = set of TCodecKind;

  { One sample as stored in a container. PTS, DTS and Duration are expressed in
    the owning track's Timescale units. Offset is the absolute file offset used
    by the reader; writers fill their own metadata records. }
  TContainerSample = record
    TrackIndex: Integer;
    Offset: Int64;
    Size: Int64;
    PTS: Int64;
    DTS: Int64;
    Duration: Int64;
    IsKey: Boolean;
  end;

  TContainerTrackInfo = record
    Index: Integer;
    TrackID: Integer;
    Kind: TTrackKind;
    Codec: TCodecKind;
    CodecName: string;
    Width: Integer;
    Height: Integer;
    SampleRate: Integer;
    Channels: Integer;
    Bitrate: Integer;
    Timescale: Int64;
    Duration: Int64;
    SampleCount: Int64;
    KeyFrameCount: Int64;
    CodecPrivate: TBytes;
    Language: string;
  end;

  TContainerTrackInfoArray = array of TContainerTrackInfo;
  TContainerSampleArray = array of TContainerSample;
  TBytesArray = array of TBytes;

  { Growable big-endian byte builder used for MP4 boxes, Matroska elements and
    codec configuration records. Intentionally simple: the sizes involved are
    metadata and codec headers, never media payloads. }
  TByteBuffer = class
  private
    FData: TBytes;
    FSize: Integer;
    procedure EnsureCapacity(AExtra: Integer);
  public
    constructor Create;
    procedure Clear;
    procedure AddByte(AValue: Byte);
    procedure AddRaw(const AData; ACount: Integer);
    procedure AddMemory(AData: PByte; ACount: Int64);
    procedure AddBytes(const AData: TBytes);
    procedure AddZeros(ACount: Integer);
    procedure AddUInt16(AValue: Word);
    procedure AddUInt24(AValue: LongWord);
    procedure AddUInt32(AValue: LongWord);
    procedure AddUInt64(AValue: UInt64);
    procedure AddInt16(AValue: SmallInt);
    procedure AddInt32(AValue: LongInt);
    procedure AddDouble(AValue: Double);
    procedure AddFourCC(const AText: string);
    procedure AddAnsiString(const AText: string);
    procedure AddBuffer(AOther: TByteBuffer);
    function ToBytes: TBytes;
    function GetData: PByte;
    property Data: PByte read GetData;
    property Size: Integer read FSize;
  end;

  { MSB-first bit reader over an unescaped RBSP byte array. Reads past the end
    return zero bits instead of raising so malformed SPS data simply fails the
    caller's validity check. }
  TBitReader = class
  private
    FData: TBytes;
    FBytePos: Integer;
    FCurByte: Byte;
    FBitsLeft: Integer;
    function NextByte: Byte;
  public
    constructor Create(const AData: TBytes);
    function ReadBit: Integer;
    function ReadBits(ACount: Integer): LongWord;
    function ReadUE: LongWord;
    function ReadSE: Int64;
    property BytePos: Integer read FBytePos;
    property BitCountLeft: Integer read FBitsLeft;
  end;

function ContainerFormatName(AFormat: TContainerFormat): string;
function CodecKindName(ACodec: TCodecKind): string;
function CodecKindToFourCC(ACodec: TCodecKind): string;
function CodecKindFromCodecID(const ACodecID: string): TCodecKind;
function IsSupportedVideoCodec(ACodec: TCodecKind): Boolean;
function IsSupportedAudioCodec(ACodec: TCodecKind): Boolean;

function BytesAppend(var ADst: TBytes; const ASrc: TBytes): Integer;
function BytesConcat(const A, B: TBytes): TBytes;
function BytesCopy(const ASrc: TBytes; AOffset, ACount: Integer): TBytes;
function BytesEqual(const A, B: TBytes): Boolean;
function BytesToHexPreview(const AData: TBytes; AMaxBytes: Integer = 32): string;

function ReadU16BE(const AData: TBytes; AOffset: Integer): Word;
function ReadU24BE(const AData: TBytes; AOffset: Integer): LongWord;
function ReadU32BE(const AData: TBytes; AOffset: Integer): LongWord;
function ReadU64BE(const AData: TBytes; AOffset: Integer): UInt64;
function ReadI16BE(const AData: TBytes; AOffset: Integer): SmallInt;
function ReadI32BE(const AData: TBytes; AOffset: Integer): LongInt;
function ReadF32BE(const AData: TBytes; AOffset: Integer): Single;
function ReadF64BE(const AData: TBytes; AOffset: Integer): Double;

procedure WriteU16BE(var AData: TBytes; AOffset: Integer; AValue: Word);
procedure WriteU32BE(var AData: TBytes; AOffset: Integer; AValue: LongWord);
procedure WriteU64BE(var AData: TBytes; AOffset: Integer; AValue: UInt64);
procedure WriteF64BE(var AData: TBytes; AOffset: Integer; AValue: Double);
procedure WriteU32LE(var AData: TBytes; AOffset: Integer; AValue: LongWord);

{ Remove emulation prevention bytes (00 00 03 -> 00 00) from an EBSP payload. }
function EBSPToRBSP(const AData: TBytes): TBytes;

{ Immediate-mode stream helpers. Return False instead of raising when the
  stream ends early. }
function StreamWriteData(AStream: TCore_Stream; const AData; ACount: Int64): Boolean;
function StreamWriteBytes(AStream: TCore_Stream; const AData: TBytes): Boolean;
function StreamReadBytes(AStream: TCore_Stream; ACount: Int64; out AData: TBytes): Boolean;
function StreamReadExact(AStream: TCore_Stream; var ABuf; ACount: Int64): Boolean;
function StreamGetSize(AStream: TCore_Stream): Int64;
function StreamRemaining(AStream: TCore_Stream; AEndPos: Int64): Int64;

implementation

constructor TByteBuffer.Create;
begin
  inherited Create;
  FData := nil;
  FSize := 0;
end;

procedure TByteBuffer.Clear;
begin
  SetLength(FData, 0);
  FSize := 0;
end;

procedure TByteBuffer.EnsureCapacity(AExtra: Integer);
var
  Need, NewCap: Integer;
begin
  Need := FSize + AExtra;
  if Need <= Length(FData) then
    Exit;
  NewCap := Length(FData) * 2;
  if NewCap < 64 then
    NewCap := 64;
  if NewCap < Need then
    NewCap := (Need + 63) and not 63;
  SetLength(FData, NewCap);
end;

procedure TByteBuffer.AddByte(AValue: Byte);
begin
  EnsureCapacity(1);
  FData[FSize] := AValue;
  Inc(FSize);
end;

procedure TByteBuffer.AddRaw(const AData; ACount: Integer);
begin
  if ACount <= 0 then
    Exit;
  EnsureCapacity(ACount);
  CopyPtr(Pointer(@AData), @FData[FSize], ACount);
  Inc(FSize, ACount);
end;

procedure TByteBuffer.AddMemory(AData: PByte; ACount: Int64);
begin
  if (AData = nil) or (ACount <= 0) or (ACount > High(Integer)) then
    Exit;
  EnsureCapacity(Integer(ACount));
  CopyPtr(AData, @FData[FSize], ACount);
  Inc(FSize, Integer(ACount));
end;

procedure TByteBuffer.AddBytes(const AData: TBytes);
begin
  if Length(AData) > 0 then
    AddMemory(@AData[0], Length(AData));
end;

procedure TByteBuffer.AddZeros(ACount: Integer);
var
  i: Integer;
begin
  if ACount <= 0 then
    Exit;
  EnsureCapacity(ACount);
  for i := 0 to ACount - 1 do
    FData[FSize + i] := 0;
  Inc(FSize, ACount);
end;

procedure TByteBuffer.AddUInt16(AValue: Word);
begin
  EnsureCapacity(2);
  FData[FSize] := Byte(AValue shr 8);
  FData[FSize + 1] := Byte(AValue and $FF);
  Inc(FSize, 2);
end;

procedure TByteBuffer.AddUInt24(AValue: LongWord);
begin
  EnsureCapacity(3);
  FData[FSize] := Byte(AValue shr 16);
  FData[FSize + 1] := Byte(AValue shr 8);
  FData[FSize + 2] := Byte(AValue and $FF);
  Inc(FSize, 3);
end;

procedure TByteBuffer.AddUInt32(AValue: LongWord);
begin
  EnsureCapacity(4);
  FData[FSize] := Byte(AValue shr 24);
  FData[FSize + 1] := Byte(AValue shr 16);
  FData[FSize + 2] := Byte(AValue shr 8);
  FData[FSize + 3] := Byte(AValue and $FF);
  Inc(FSize, 4);
end;

procedure TByteBuffer.AddUInt64(AValue: UInt64);
begin
  EnsureCapacity(8);
  FData[FSize] := Byte(AValue shr 56);
  FData[FSize + 1] := Byte(AValue shr 48);
  FData[FSize + 2] := Byte(AValue shr 40);
  FData[FSize + 3] := Byte(AValue shr 32);
  FData[FSize + 4] := Byte(AValue shr 24);
  FData[FSize + 5] := Byte(AValue shr 16);
  FData[FSize + 6] := Byte(AValue shr 8);
  FData[FSize + 7] := Byte(AValue and $FF);
  Inc(FSize, 8);
end;

procedure TByteBuffer.AddInt16(AValue: SmallInt);
begin
  AddUInt16(Word(AValue));
end;

procedure TByteBuffer.AddInt32(AValue: LongInt);
begin
  AddUInt32(LongWord(AValue));
end;

procedure TByteBuffer.AddDouble(AValue: Double);
var
  Raw: UInt64;
begin
  CopyPtr(@AValue, @Raw, SizeOf(Raw));
  AddUInt64(Raw);
end;

procedure TByteBuffer.AddFourCC(const AText: string);
var
  i: Integer;
  S: string;
begin
  S := AText;
  if Length(S) < 4 then
    S := S + StringOfChar(' ', 4 - Length(S));
  for i := 1 to 4 do
    AddByte(Ord(S[i]));
end;

procedure TByteBuffer.AddAnsiString(const AText: string);
var
  i: Integer;
begin
  for i := 1 to Length(AText) do
    AddByte(Ord(AText[i]));
end;

procedure TByteBuffer.AddBuffer(AOther: TByteBuffer);
begin
  if (AOther <> nil) and (AOther.Size > 0) then
    AddRaw(AOther.FData[0], AOther.Size);
end;

function TByteBuffer.ToBytes: TBytes;
begin
  Result := nil;
  if FSize > 0 then
    begin
      SetLength(Result, FSize);
      CopyPtr(@FData[0], @Result[0], FSize);
    end;
end;

function TByteBuffer.GetData: PByte;
begin
  if (FSize > 0) and (Length(FData) > 0) then
    Result := @FData[0]
  else
    Result := nil;
end;

constructor TBitReader.Create(const AData: TBytes);
begin
  inherited Create;
  FData := AData;
  FBytePos := 0;
  FCurByte := 0;
  FBitsLeft := 0;
end;

function TBitReader.NextByte: Byte;
begin
  if FBytePos < Length(FData) then
    begin
      Result := FData[FBytePos];
      Inc(FBytePos);
    end
  else
    Result := 0;
end;

function TBitReader.ReadBit: Integer;
begin
  if FBitsLeft = 0 then
    begin
      FCurByte := NextByte;
      FBitsLeft := 8;
    end;
  Result := (FCurByte shr 7) and 1;
  FCurByte := Byte(FCurByte shl 1);
  Dec(FBitsLeft);
end;

function TBitReader.ReadBits(ACount: Integer): LongWord;
var
  i: Integer;
begin
  Result := 0;
  if ACount <= 0 then
    Exit;
  if ACount > 32 then
    ACount := 32;
  for i := 1 to ACount do
    Result := (Result shl 1) or LongWord(ReadBit);
end;

function TBitReader.ReadUE: LongWord;
var
  Zeros: Integer;
  Suffix: LongWord;
begin
  Zeros := 0;
  while (ReadBit = 0) and (Zeros < 31) do
    Inc(Zeros);
  if Zeros >= 31 then
    begin
      Result := 0;
      Exit;
    end;
  Suffix := ReadBits(Zeros);
  Result := ((LongWord(1) shl Zeros) - 1) + Suffix;
end;

function TBitReader.ReadSE: Int64;
var
  CodeNum: LongWord;
begin
  CodeNum := ReadUE;
  if (CodeNum and 1) = 1 then
    Result := (Int64(CodeNum) + 1) div 2
  else
    Result := -(Int64(CodeNum) div 2);
end;

function ContainerFormatName(AFormat: TContainerFormat): string;
begin
  case AFormat of
    cfMP4: Result := 'MP4';
    cfMKV: Result := 'MKV';
    cfFLAC: Result := 'FLAC';
  else
    Result := 'Unknown';
  end;
end;

function CodecKindName(ACodec: TCodecKind): string;
begin
  case ACodec of
    ckH264: Result := 'H.264 / AVC';
    ckH265: Result := 'H.265 / HEVC';
    ckMP3: Result := 'MP3';
    ckAAC: Result := 'AAC';
    ckFLAC: Result := 'FLAC';
    ckOpus: Result := 'Opus';
    ckGIF: Result := 'GIF (LZW)';
  else
    Result := 'Unknown';
  end;
end;

function CodecKindToFourCC(ACodec: TCodecKind): string;
begin
  case ACodec of
    ckH264: Result := 'avc1';
    ckH265: Result := 'hvc1';
    ckMP3: Result := 'mp4a';
    ckAAC: Result := 'mp4a';
    ckFLAC: Result := 'fLaC';
    ckOpus: Result := 'Opus';
    ckGIF: Result := 'GIF ';
  else
    Result := '    ';
  end;
end;

function CodecKindFromCodecID(const ACodecID: string): TCodecKind;
begin
  if ACodecID = 'V_MPEG4/ISO/AVC' then
    Result := ckH264
  else if ACodecID = 'V_MPEGH/ISO/HEVC' then
    Result := ckH265
  else if ACodecID = 'A_MPEG/L3' then
    Result := ckMP3
  else if (ACodecID = 'A_AAC') or (Pos('A_AAC/', ACodecID) = 1) then
    Result := ckAAC
  else if ACodecID = 'A_FLAC' then
    Result := ckFLAC
  else if ACodecID = 'A_OPUS' then
    Result := ckOpus
  else if ACodecID = 'V_GIF' then
    Result := ckGIF
  else
    Result := ckUnknown;
end;

function IsSupportedVideoCodec(ACodec: TCodecKind): Boolean;
begin
  Result := ACodec in [ckH264, ckH265, ckGIF];
end;

function IsSupportedAudioCodec(ACodec: TCodecKind): Boolean;
begin
  Result := ACodec in [ckMP3, ckAAC, ckFLAC, ckOpus];
end;

function BytesAppend(var ADst: TBytes; const ASrc: TBytes): Integer;
var
  OldLen, AddLen: Integer;
begin
  OldLen := Length(ADst);
  AddLen := Length(ASrc);
  if AddLen > 0 then
    begin
      SetLength(ADst, OldLen + AddLen);
      CopyPtr(@ASrc[0], @ADst[OldLen], AddLen);
    end;
  Result := OldLen + AddLen;
end;

function BytesConcat(const A, B: TBytes): TBytes;
begin
  Result := nil;
  if Length(A) > 0 then
    begin
      SetLength(Result, Length(A));
      CopyPtr(@A[0], @Result[0], Length(A));
    end;
  if Length(B) > 0 then
    BytesAppend(Result, B);
end;

function BytesCopy(const ASrc: TBytes; AOffset, ACount: Integer): TBytes;
begin
  Result := nil;
  if AOffset < 0 then
    begin
      Dec(ACount, AOffset);
      AOffset := 0;
    end;
  if AOffset > Length(ASrc) then
    ACount := 0;
  if ACount > Length(ASrc) - AOffset then
    ACount := Length(ASrc) - AOffset;
  if ACount > 0 then
    begin
      SetLength(Result, ACount);
      CopyPtr(@ASrc[AOffset], @Result[0], ACount);
    end;
end;

function BytesEqual(const A, B: TBytes): Boolean;
begin
  Result := (Length(A) = Length(B)) and
    ((Length(A) = 0) or CompareMem(@A[0], @B[0], Length(A)));
end;

function BytesToHexPreview(const AData: TBytes; AMaxBytes: Integer): string;
var
  i, n: Integer;
begin
  n := Length(AData);
  if n > AMaxBytes then
    n := AMaxBytes;
  Result := '';
  for i := 0 to n - 1 do
    begin
      if i > 0 then
        Result := Result + ' ';
      Result := Result + LowerCase(IntToHex(AData[i], 2));
    end;
  if Length(AData) > n then
    Result := Result + ' ...';
end;

function ReadU16BE(const AData: TBytes; AOffset: Integer): Word;
begin
  if (AOffset < 0) or (AOffset + 2 > Length(AData)) then
    begin
      Result := 0;
      Exit;
    end;
  Result := (Word(AData[AOffset]) shl 8) or Word(AData[AOffset + 1]);
end;

function ReadU24BE(const AData: TBytes; AOffset: Integer): LongWord;
begin
  if (AOffset < 0) or (AOffset + 3 > Length(AData)) then
    begin
      Result := 0;
      Exit;
    end;
  Result := (LongWord(AData[AOffset]) shl 16) or
    (LongWord(AData[AOffset + 1]) shl 8) or
    LongWord(AData[AOffset + 2]);
end;

function ReadU32BE(const AData: TBytes; AOffset: Integer): LongWord;
begin
  if (AOffset < 0) or (AOffset + 4 > Length(AData)) then
    begin
      Result := 0;
      Exit;
    end;
  Result := (LongWord(AData[AOffset]) shl 24) or
    (LongWord(AData[AOffset + 1]) shl 16) or
    (LongWord(AData[AOffset + 2]) shl 8) or
    LongWord(AData[AOffset + 3]);
end;

function ReadU64BE(const AData: TBytes; AOffset: Integer): UInt64;
var
  Hi, Lo: LongWord;
begin
  if (AOffset < 0) or (AOffset + 8 > Length(AData)) then
    begin
      Result := 0;
      Exit;
    end;
  Hi := ReadU32BE(AData, AOffset);
  Lo := ReadU32BE(AData, AOffset + 4);
  Result := (UInt64(Hi) shl 32) or UInt64(Lo);
end;

function ReadI16BE(const AData: TBytes; AOffset: Integer): SmallInt;
begin
  Result := SmallInt(ReadU16BE(AData, AOffset));
end;

function ReadI32BE(const AData: TBytes; AOffset: Integer): LongInt;
begin
  Result := LongInt(ReadU32BE(AData, AOffset));
end;

function ReadF32BE(const AData: TBytes; AOffset: Integer): Single;
var
  Raw: LongWord;
begin
  Raw := ReadU32BE(AData, AOffset);
  CopyPtr(@Raw, @Result, SizeOf(Result));
end;

function ReadF64BE(const AData: TBytes; AOffset: Integer): Double;
var
  Raw: UInt64;
begin
  Raw := ReadU64BE(AData, AOffset);
  CopyPtr(@Raw, @Result, SizeOf(Result));
end;

procedure WriteU16BE(var AData: TBytes; AOffset: Integer; AValue: Word);
begin
  if (AOffset >= 0) and (AOffset + 2 <= Length(AData)) then
    begin
      AData[AOffset] := Byte(AValue shr 8);
      AData[AOffset + 1] := Byte(AValue and $FF);
    end;
end;

procedure WriteU32BE(var AData: TBytes; AOffset: Integer; AValue: LongWord);
begin
  if (AOffset >= 0) and (AOffset + 4 <= Length(AData)) then
    begin
      AData[AOffset] := Byte(AValue shr 24);
      AData[AOffset + 1] := Byte(AValue shr 16);
      AData[AOffset + 2] := Byte(AValue shr 8);
      AData[AOffset + 3] := Byte(AValue and $FF);
    end;
end;

procedure WriteU64BE(var AData: TBytes; AOffset: Integer; AValue: UInt64);
begin
  if (AOffset >= 0) and (AOffset + 8 <= Length(AData)) then
    begin
      AData[AOffset] := Byte(AValue shr 56);
      AData[AOffset + 1] := Byte(AValue shr 48);
      AData[AOffset + 2] := Byte(AValue shr 40);
      AData[AOffset + 3] := Byte(AValue shr 32);
      AData[AOffset + 4] := Byte(AValue shr 24);
      AData[AOffset + 5] := Byte(AValue shr 16);
      AData[AOffset + 6] := Byte(AValue shr 8);
      AData[AOffset + 7] := Byte(AValue and $FF);
    end;
end;

procedure WriteF64BE(var AData: TBytes; AOffset: Integer; AValue: Double);
var
  Raw: UInt64;
begin
  CopyPtr(@AValue, @Raw, SizeOf(Raw));
  WriteU64BE(AData, AOffset, Raw);
end;

procedure WriteU32LE(var AData: TBytes; AOffset: Integer; AValue: LongWord);
begin
  if (AOffset >= 0) and (AOffset + 4 <= Length(AData)) then
    begin
      AData[AOffset] := Byte(AValue and $FF);
      AData[AOffset + 1] := Byte(AValue shr 8);
      AData[AOffset + 2] := Byte(AValue shr 16);
      AData[AOffset + 3] := Byte(AValue shr 24);
    end;
end;

function EBSPToRBSP(const AData: TBytes): TBytes;
var
  i, n, zeros: Integer;
  B: Byte;
begin
  Result := nil;
  n := Length(AData);
  if n = 0 then
    Exit;
  SetLength(Result, n);
  i := 0;
  zeros := 0;
  n := 0;
  while i < Length(AData) do
    begin
      B := AData[i];
      if (zeros >= 2) and (B = 3) then
        begin
          { Emulation prevention byte: skip it and reset the zero run. }
          zeros := 0;
          Inc(i);
          Continue;
        end;
      Result[n] := B;
      Inc(n);
      if B = 0 then
        Inc(zeros)
      else
        zeros := 0;
      Inc(i);
    end;
  if n < Length(Result) then
    SetLength(Result, n);
end;

function StreamWriteData(AStream: TCore_Stream; const AData; ACount: Int64): Boolean;
begin
  Result := False;
  if (AStream = nil) or (ACount < 0) then
    Exit;
  try
    if ACount > 0 then
      AStream.WriteBuffer(AData, ACount);
    Result := True;
  except
    Result := False;
  end;
end;

function StreamWriteBytes(AStream: TCore_Stream; const AData: TBytes): Boolean;
begin
  Result := False;
  if (AStream = nil) then
    Exit;
  try
    if Length(AData) > 0 then
      AStream.WriteBuffer(AData[0], Length(AData));
    Result := True;
  except
    Result := False;
  end;
end;

function StreamReadExact(AStream: TCore_Stream; var ABuf; ACount: Int64): Boolean;
begin
  Result := False;
  if (AStream = nil) or (ACount < 0) then
    Exit;
  if ACount = 0 then
    begin
      Result := True;
      Exit;
    end;
  try
    if AStream.Read(ABuf, ACount) <> ACount then
      begin
        Result := False;
        Exit;
      end;
    Result := True;
  except
    Result := False;
  end;
end;

function StreamReadBytes(AStream: TCore_Stream; ACount: Int64; out AData: TBytes): Boolean;
begin
  Result := False;
  AData := nil;
  if (AStream = nil) or (ACount < 0) or (ACount > High(Integer)) then
    Exit;
  if ACount = 0 then
    begin
      Result := True;
      Exit;
    end;
  SetLength(AData, ACount);
  if not StreamReadExact(AStream, AData[0], ACount) then
    begin
      AData := nil;
      Result := False;
      Exit;
    end;
  Result := True;
end;

function StreamGetSize(AStream: TCore_Stream): Int64;
var
  Old: Int64;
begin
  if AStream = nil then
    begin
      Result := -1;
      Exit;
    end;
  try
    Old := AStream.Position;
    Result := AStream.Seek(0, soEnd);
    AStream.Position := Old;
  except
    Result := -1;
  end;
end;

function StreamRemaining(AStream: TCore_Stream; AEndPos: Int64): Int64;
begin
  Result := AEndPos - AStream.Position;
  if Result < 0 then
    Result := 0;
end;

end.
