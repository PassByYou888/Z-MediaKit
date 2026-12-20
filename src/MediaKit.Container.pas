unit MediaKit.Container;

{ Unified facade for the Z.Container media container library.

  Provides one writer/reader API over MP4 and Matroska (MKV), plus high-level
  file helpers that mux raw Annex-B H.264/H.265 video and MPEG-1 Layer III
  audio into a container, or demux a container back into raw streams that the
  native Z.h264 / Z.h265 readers and Z.MP3 decoder can consume directly.

  Typical use:
    ContainerMuxRawFiles(cfMP4, 'video.h264', 'audio.mp3', 'out.mp4', 30, 1, err);
    ContainerMuxRawFiles(cfMKV, 'video.h265', 'audio.mp3', 'out.mkv', 30, 1, err);
    ContainerProbeFile('out.mp4', desc);
    ContainerDemuxFile('out.mp4', 'video.h264', 'audio.mp3', err);
  All paths are plain caller-supplied paths; the library never hard-codes any
  absolute directory. }

{$DEFINE FPC_DELPHI_MODE}
{$I ..\dep\Z.Define.inc}
{$POINTERMATH ON}

interface

uses
  SysUtils, Classes, Math, Z.Core,
  MediaKit.Container.Types, MediaKit.Container.Codec, MediaKit.Container.Base, MediaKit.Container.MP4,
  MediaKit.Container.MKV, MediaKit.Container.FLAC;

type
  { Thin polymorphic facade: the format writers/readers live behind the common
    base classes, so callers can also use TMP4Writer / TMKVWriter directly. }
  TContainerWriter = class
  private
    FFormat: TContainerFormat;
    FWriter: TContainerWriterBase;
    function GetLastError: string;
  public
    constructor Create(AFormat: TContainerFormat; const AFileName: string);
    constructor CreateStream(AFormat: TContainerFormat; AStream: TCore_Stream;
      AOwnStream: Boolean = False);
    destructor Destroy; override;
    function SetVideoTrack(ACodecClass: TContainerVideoCodecClass;
      AWidth, AHeight, AFPSNum, AFPSDen: Integer;
      const ACodecPrivate: TBytes): Boolean; overload;
    function SetVideoTrack(ACodec: TCodecKind; AWidth, AHeight,
      AFPSNum, AFPSDen: Integer; const ACodecPrivate: TBytes): Boolean; overload;
    function SetAudioTrack(ACodecClass: TContainerAudioCodecClass;
      ASampleRate, AChannels, ABitrateKbps: Integer;
      const ACodecPrivate: TBytes): Boolean; overload;
    function SetAudioTrack(ACodecClass: TContainerAudioCodecClass;
      ASampleRate, AChannels, ABitrateKbps: Integer): Boolean; overload;
    function SetAudioTrackMP3(ASampleRate, AChannels, ABitrateKbps: Integer): Boolean;
    function AddVideoSample(AData: PByte; ASize: Int64; APTS, ADuration: Int64;
      AKey: Boolean): Boolean;
    function AddVideoFrame(AData: PByte; ASize: Int64; AKey: Boolean): Boolean;
    function AddAudioSample(AData: PByte; ASize: Int64; APTS,
      ADuration: Int64): Boolean;
    function AddAudioFrame(AData: PByte; ASize: Int64): Boolean;
    function UpdateAudioCodecPrivate(const ACodecPrivate: TBytes): Boolean;
    function Finish: Boolean;
    property Format: TContainerFormat read FFormat;
    property LastError: string read GetLastError;
  end;

  TContainerReader = class
  private
    FFormat: TContainerFormat;
    FReader: TContainerReaderBase;
    FLastError: string;
    function GetOpened: Boolean;
    function GetLastError: string;
  public
    constructor Create;
    destructor Destroy; override;
    function OpenFile(const AFileName: string): Boolean;
    { Opens a container directly from a TCore_Stream. The format is detected
      from the leading bytes; ownership of AStream follows AOwnStream. }
    function OpenStream(AStream: TCore_Stream;
      AOwnStream: Boolean = False): Boolean;
    procedure Close;
    property Opened: Boolean read GetOpened;
    property Format: TContainerFormat read FFormat;
    property LastError: string read GetLastError;
    function TrackCount: Integer;
    function TrackInfo(AIndex: Integer): TContainerTrackInfo;
    function SampleCount(ATrackIndex: Integer): Int64;
    function SampleInfo(ATrackIndex: Integer; ASampleIndex: Int64): TContainerSample;
    function ReadSample(ATrackIndex: Integer; ASampleIndex: Int64;
      out AData: PByte; out ASize: Int64): Boolean;
  end;

function ContainerDetectFileFormat(const AFileName: string;
  out AFormat: TContainerFormat): Boolean;
function ContainerDetectStreamFormat(AStream: TCore_Stream;
  out AFormat: TContainerFormat): Boolean;
function ContainerProbeFile(const AFileName: string;
  out ADescription: string): Boolean;
function ContainerDescribeFile(const AFileName: string): string;
function ContainerDetectRawAudioFile(const AFileName: string;
  out ACodec: TCodecKind): Boolean;
function ContainerMuxRawFilesEx(AFormat: TContainerFormat;
  const AVideoFile, AAudioFile, AOutputFile: string;
  AFPSNum, AFPSDen: Integer; AAudioCodec: TCodecKind;
  out AError: string): Boolean;
function ContainerMuxRawFiles(AFormat: TContainerFormat;
  const AVideoFile, AAudioFile, AOutputFile: string;
  AFPSNum: Integer; AFPSDen: Integer; out AError: string): Boolean;
function ContainerDemuxFile(const AInputFile, AOutputVideoFile,
  AOutputAudioFile: string; out AError: string): Boolean;

implementation

function ReadWholeFile(const AFileName: string; out AData: TBytes;
  out AError: string): Boolean;
var
  fs: TCore_FileStream;
  size: Int64;
begin
  Result := False;
  AData := nil;
  AError := '';
  if not FileExists(AFileName) then
    begin
      AError := 'file not found: ' + AFileName;
      Exit;
    end;
  fs := TCore_FileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
  try
    size := fs.Size;
    if (size < 0) or (size > High(Integer)) then
      begin
        AError := 'file is too large for in-memory processing: ' + AFileName;
        Exit;
      end;
    if not StreamReadBytes(fs, size, AData) then
      begin
        AError := 'failed to read file: ' + AFileName;
        Exit;
      end;
    Result := True;
  finally
    fs.Free;
  end;
end;

function WriteWholeFile(const AFileName: string; const AData: TBytes;
  out AError: string): Boolean;
var
  fs: TCore_FileStream;
begin
  Result := False;
  AError := '';
  try
    fs := TCore_FileStream.Create(AFileName, fmCreate);
    try
      if Length(AData) > 0 then
        if not StreamWriteBytes(fs, AData) then
          begin
            AError := 'failed to write file: ' + AFileName;
            Exit;
          end;
      Result := True;
    finally
      fs.Free;
    end;
  except
    on E: Core_Exception do
      begin
        AError := 'file write error: ' + E.Message;
        Result := False;
      end;
  end;
end;

function WriteWholeBuffer(const AFileName: string; ABuffer: TByteBuffer;
  out AError: string): Boolean;
var
  fs: TCore_FileStream;
begin
  Result := False;
  AError := '';
  try
    fs := TCore_FileStream.Create(AFileName, fmCreate);
    try
      if (ABuffer <> nil) and (ABuffer.Size > 0) then
        if not StreamWriteData(fs, ABuffer.Data^, ABuffer.Size) then
          begin
            AError := 'failed to write file: ' + AFileName;
            Exit;
          end;
      Result := True;
    finally
      fs.Free;
    end;
  except
    on E: Core_Exception do
      begin
        AError := 'file write error: ' + E.Message;
        Result := False;
      end;
  end;
end;

{ -------------------------------------------------------------------------- }
{ TContainerWriter                                                           }
{ -------------------------------------------------------------------------- }

constructor TContainerWriter.Create(AFormat: TContainerFormat;
  const AFileName: string);
begin
  inherited Create;
  FFormat := AFormat;
  case AFormat of
    cfMP4: FWriter := TMP4Writer.Create(AFileName);
    cfFLAC: FWriter := TFLACContainerWriter.Create(AFileName);
  else
    FWriter := TMKVWriter.Create(AFileName);
  end;
end;

constructor TContainerWriter.CreateStream(AFormat: TContainerFormat;
  AStream: TCore_Stream; AOwnStream: Boolean);
begin
  inherited Create;
  FFormat := AFormat;
  case AFormat of
    cfMP4: FWriter := TMP4Writer.Create(AStream, AOwnStream);
    cfFLAC: FWriter := TFLACContainerWriter.Create(AStream, AOwnStream);
  else
    FWriter := TMKVWriter.Create(AStream, AOwnStream);
  end;
end;

destructor TContainerWriter.Destroy;
begin
  FWriter.Free;
  inherited Destroy;
end;

function TContainerWriter.GetLastError: string;
begin
  if FWriter <> nil then
    Result := FWriter.LastError
  else
    Result := 'container writer is not initialized';
end;

function TContainerWriter.SetVideoTrack(ACodecClass: TContainerVideoCodecClass;
  AWidth, AHeight, AFPSNum, AFPSDen: Integer;
  const ACodecPrivate: TBytes): Boolean;
begin
  if FWriter <> nil then
    Result := FWriter.SetVideoTrack(ACodecClass, AWidth, AHeight, AFPSNum,
      AFPSDen, ACodecPrivate)
  else
    Result := False;
end;

function TContainerWriter.SetVideoTrack(ACodec: TCodecKind; AWidth, AHeight,
  AFPSNum, AFPSDen: Integer; const ACodecPrivate: TBytes): Boolean;
begin
  if FWriter <> nil then
    Result := FWriter.SetVideoTrack(ACodec, AWidth, AHeight, AFPSNum,
      AFPSDen, ACodecPrivate)
  else
    Result := False;
end;

function TContainerWriter.SetAudioTrack(ACodecClass: TContainerAudioCodecClass;
  ASampleRate, AChannels, ABitrateKbps: Integer;
  const ACodecPrivate: TBytes): Boolean;
begin
  if FWriter <> nil then
    Result := FWriter.SetAudioTrack(ACodecClass, ASampleRate, AChannels,
      ABitrateKbps, ACodecPrivate)
  else
    Result := False;
end;

function TContainerWriter.SetAudioTrack(ACodecClass: TContainerAudioCodecClass;
  ASampleRate, AChannels, ABitrateKbps: Integer): Boolean;
begin
  if FWriter <> nil then
    Result := FWriter.SetAudioTrack(ACodecClass, ASampleRate, AChannels,
      ABitrateKbps)
  else
    Result := False;
end;

function TContainerWriter.SetAudioTrackMP3(ASampleRate, AChannels,
  ABitrateKbps: Integer): Boolean;
begin
  if FWriter <> nil then
    Result := FWriter.SetAudioTrackMP3(ASampleRate, AChannels, ABitrateKbps)
  else
    Result := False;
end;

function TContainerWriter.AddVideoSample(AData: PByte; ASize: Int64;
  APTS, ADuration: Int64; AKey: Boolean): Boolean;
begin
  if FWriter <> nil then
    Result := FWriter.AddVideoSample(AData, ASize, APTS, ADuration, AKey)
  else
    Result := False;
end;

function TContainerWriter.AddVideoFrame(AData: PByte; ASize: Int64;
  AKey: Boolean): Boolean;
begin
  if FWriter <> nil then
    Result := FWriter.AddVideoFrame(AData, ASize, AKey)
  else
    Result := False;
end;

function TContainerWriter.AddAudioSample(AData: PByte; ASize: Int64;
  APTS, ADuration: Int64): Boolean;
begin
  if FWriter <> nil then
    Result := FWriter.AddAudioSample(AData, ASize, APTS, ADuration)
  else
    Result := False;
end;

function TContainerWriter.AddAudioFrame(AData: PByte;
  ASize: Int64): Boolean;
begin
  if FWriter <> nil then
    Result := FWriter.AddAudioFrame(AData, ASize)
  else
    Result := False;
end;

function TContainerWriter.UpdateAudioCodecPrivate(
  const ACodecPrivate: TBytes): Boolean;
begin
  if FWriter <> nil then
    Result := FWriter.UpdateAudioCodecPrivate(ACodecPrivate)
  else
    Result := False;
end;

function TContainerWriter.Finish: Boolean;
begin
  if FWriter <> nil then
    Result := FWriter.Finish
  else
    Result := False;
end;

{ -------------------------------------------------------------------------- }
{ TContainerReader                                                           }
{ -------------------------------------------------------------------------- }

constructor TContainerReader.Create;
begin
  inherited Create;
  FFormat := cfMP4;
  FReader := nil;
  FLastError := '';
end;

destructor TContainerReader.Destroy;
begin
  Close;
  inherited Destroy;
end;

function TContainerReader.GetOpened: Boolean;
begin
  Result := (FReader <> nil) and FReader.Opened;
end;

function TContainerReader.GetLastError: string;
begin
  if FLastError <> '' then
    Result := FLastError
  else if FReader <> nil then
    Result := FReader.LastError
  else
    Result := '';
end;

procedure TContainerReader.Close;
begin
  FReader.Free;
  FReader := nil;
  FLastError := '';
end;

function DetectContainerFormatHeader(const AHeader: TBytes;
  out AFormat: TContainerFormat): Boolean;
begin
  Result := False;
  AFormat := cfMP4;
  if (Length(AHeader) >= 4) and (AHeader[0] = Ord('f')) and
    (AHeader[1] = Ord('L')) and (AHeader[2] = Ord('a')) and
    (AHeader[3] = Ord('C')) then
    begin
      AFormat := cfFLAC;
      Result := True;
    end
  else if (Length(AHeader) >= 4) and (AHeader[0] = $1A) and
    (AHeader[1] = $45) and (AHeader[2] = $DF) and
    (AHeader[3] = $A3) then
    begin
      AFormat := cfMKV;
      Result := True;
    end
  else if (Length(AHeader) >= 8) and (AHeader[4] = Ord('f')) and
    (AHeader[5] = Ord('t')) and (AHeader[6] = Ord('y')) and
    (AHeader[7] = Ord('p')) then
    begin
      AFormat := cfMP4;
      Result := True;
    end;
end;

function ContainerDetectStreamFormat(AStream: TCore_Stream;
  out AFormat: TContainerFormat): Boolean;
var
  header: TBytes;
  n: Integer;
begin
  Result := False;
  AFormat := cfMP4;
  if AStream = nil then
    Exit;
  try
    AStream.Position := 0;
    n := Integer(Min(Int64(16), AStream.Size));
    if n < 8 then
      Exit;
    if not StreamReadBytes(AStream, n, header) then
      Exit;
    Result := DetectContainerFormatHeader(header, AFormat);
  except
    Result := False;
  end;
end;

function TContainerReader.OpenFile(const AFileName: string): Boolean;
var
  fs: TCore_FileStream;
begin
  Result := False;
  Close;
  if not FileExists(AFileName) then
    begin
      FLastError := 'file not found: ' + AFileName;
      Exit;
    end;
  try
    fs := TCore_FileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
  except
    on E: Core_Exception do
      begin
        FLastError := 'open error: ' + E.Message;
        Exit;
      end;
  end;
  { OpenStream takes ownership of fs and frees it on failure. }
  Result := OpenStream(fs, True);
end;

function TContainerReader.OpenStream(AStream: TCore_Stream;
  AOwnStream: Boolean): Boolean;
var
  header: TBytes;
  n: Integer;
  fmt: TContainerFormat;
  rd: TContainerReaderBase;
  consumed: Boolean;
begin
  Result := False;
  Close;
  if AStream = nil then
    begin
      FLastError := 'input stream is nil';
      Exit;
    end;
  consumed := False;
  try
    AStream.Position := 0;
    n := Integer(Min(Int64(16), AStream.Size));
    if n <= 0 then
      begin
        FLastError := 'input stream is empty';
        if AOwnStream then
          AStream.Free;
        Exit;
      end;
    if not StreamReadBytes(AStream, n, header) then
      begin
        FLastError := 'failed to read stream header';
        if AOwnStream then
          AStream.Free;
        Exit;
      end;
    if not DetectContainerFormatHeader(header, fmt) then
      begin
        FLastError := 'unrecognized container format (expected MP4 ftyp, MKV EBML or FLAC fLaC)';
        if AOwnStream then
          AStream.Free;
        Exit;
      end;
    FFormat := fmt;
    case FFormat of
      cfFLAC: rd := TFLACContainerReader.Create;
      cfMKV: rd := TMKVReader.Create;
    else
      rd := TMP4Reader.Create;
    end;
    AStream.Position := 0;
    consumed := True;
    if not rd.OpenStream(AStream, AOwnStream) then
      begin
        FLastError := rd.LastError;
        rd.Free;
        Exit;
      end;
    FReader := rd;
    Result := True;
  except
    on E: Core_Exception do
      begin
        FLastError := 'open error: ' + E.Message;
        if (not consumed) and AOwnStream then
          AStream.Free;
        Close;
        Result := False;
      end;
  end;
end;

function TContainerReader.TrackCount: Integer;
begin
  if FReader <> nil then
    Result := FReader.TrackCount
  else
    Result := 0;
end;

function TContainerReader.TrackInfo(AIndex: Integer): TContainerTrackInfo;
begin
  if FReader <> nil then
    Result := FReader.TrackInfo(AIndex)
  else
    FillChar(Result, SizeOf(Result), 0);
end;

function TContainerReader.SampleCount(ATrackIndex: Integer): Int64;
begin
  if FReader <> nil then
    Result := FReader.SampleCount(ATrackIndex)
  else
    Result := 0;
end;

function TContainerReader.SampleInfo(ATrackIndex: Integer;
  ASampleIndex: Int64): TContainerSample;
begin
  if FReader <> nil then
    Result := FReader.SampleInfo(ATrackIndex, ASampleIndex)
  else
    FillChar(Result, SizeOf(Result), 0);
end;

function TContainerReader.ReadSample(ATrackIndex: Integer;
  ASampleIndex: Int64; out AData: PByte; out ASize: Int64): Boolean;
begin
  AData := nil;
  ASize := 0;
  if FReader <> nil then
    Result := FReader.ReadSample(ATrackIndex, ASampleIndex, AData, ASize)
  else
    begin
      FLastError := 'container reader is not open';
      Result := False;
    end;
end;
{ -------------------------------------------------------------------------- }
{ High-level file helpers                                                    }
{ -------------------------------------------------------------------------- }

function ContainerDetectFileFormat(const AFileName: string;
  out AFormat: TContainerFormat): Boolean;
var
  fs: TCore_FileStream;
begin
  Result := False;
  AFormat := cfMP4;
  if not FileExists(AFileName) then
    Exit;
  try
    fs := TCore_FileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
    try
      Result := ContainerDetectStreamFormat(fs, AFormat);
    finally
      fs.Free;
    end;
  except
    Result := False;
  end;
end;

function ContainerProbeFile(const AFileName: string;
  out ADescription: string): Boolean;
var
  rd: TContainerReader;
  i: Integer;
  ti: TContainerTrackInfo;
  lines: string;
begin
  Result := False;
  ADescription := '';
  rd := TContainerReader.Create;
  try
    if not rd.OpenFile(AFileName) then
      begin
        ADescription := 'ERROR: ' + rd.LastError;
        Exit;
      end;
    lines := 'file: ' + AFileName + #13#10 +
      ContainerFormatName(rd.Format) + ' container' + #13#10 +
      'tracks: ' + IntToStr(rd.TrackCount);
    for i := 0 to rd.TrackCount - 1 do
      begin
        ti := rd.TrackInfo(i);
        if ti.Kind = tkVideo then
          lines := lines + #13#10 + Format('  track %d: id=%d video codec=%s %dx%d timescale=%d duration=%d samples=%d keys=%d private=%d bytes',
            [i, ti.TrackID, ti.CodecName, ti.Width, ti.Height, ti.Timescale,
             ti.Duration, ti.SampleCount, ti.KeyFrameCount,
             Length(ti.CodecPrivate)])
        else
          lines := lines + #13#10 + Format('  track %d: id=%d audio codec=%s rate=%d channels=%d bitrate=%d timescale=%d duration=%d samples=%d private=%d bytes',
            [i, ti.TrackID, ti.CodecName, ti.SampleRate, ti.Channels,
             ti.Bitrate, ti.Timescale, ti.Duration, ti.SampleCount,
             Length(ti.CodecPrivate)]);
      end;
    ADescription := lines;
    Result := True;
  finally
    rd.Free;
  end;
end;

function ContainerDescribeFile(const AFileName: string): string;
begin
  if not ContainerProbeFile(AFileName, Result) then
    Result := '';
end;

function ContainerDetectRawAudioFile(const AFileName: string;
  out ACodec: TCodecKind): Boolean;
var
  fs: TCore_FileStream;
  data: TBytes;
  n: Integer;
begin
  Result := False;
  ACodec := ckUnknown;
  if not FileExists(AFileName) then
    Exit;
  try
    fs := TCore_FileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
    try
      n := Integer(Min(Int64(65536), fs.Size));
      if n <= 0 then
        Exit;
      SetLength(data, n);
      fs.ReadBuffer(data[0], n);
    finally
      fs.Free;
    end;
    ACodec := DetectRawAudioCodec(data);
    Result := ACodec <> ckUnknown;
  except
    Result := False;
  end;
end;

function ContainerMuxRawFilesEx(AFormat: TContainerFormat;
  const AVideoFile, AAudioFile, AOutputFile: string;
  AFPSNum, AFPSDen: Integer; AAudioCodec: TCodecKind;
  out AError: string): Boolean;
var
  videoData, audioData: TBytes;
  vcodec, acodec: TCodecKind;
  vpriv: TBytes;
  vw, vh: Integer;
  vf: TAnnexBFrameArray;
  aFrameSet: TBytesArray;
  aDurs: TArray<Integer>;
  ainfo: TContainerAudioStreamInfo;
  aclass: TContainerAudioCodecClass;
  err: string;
  wr: TContainerWriter;
  hasVideo, hasAudio: Boolean;
  vi, ai: Integer;
  aPts: Int64;
  aDur: Integer;
  vTime, aTime: Double;
  vp, ap: PByte;
begin
  Result := False;
  AError := '';
  hasVideo := AVideoFile <> '';
  hasAudio := AAudioFile <> '';
  if (not hasVideo) and (not hasAudio) then
    begin
      AError := 'at least one of video or audio input is required';
      Exit;
    end;
  if AFormat = cfFLAC then
    begin
      if hasVideo then
        begin
          AError := 'FLAC container is audio-only and cannot carry video';
          Exit;
        end;
      if not hasAudio then
        begin
          AError := 'FLAC container requires an audio input';
          Exit;
        end;
    end;
  if AOutputFile = '' then
    begin
      AError := 'output file path is empty';
      Exit;
    end;
  vpriv := nil;
  vcodec := ckUnknown;
  vw := 0;
  vh := 0;
  vf := nil;
  aFrameSet := nil;
  aDurs := nil;
  FillChar(ainfo, SizeOf(ainfo), 0);
  acodec := ckUnknown;
  if hasVideo then
    begin
      if (AFPSNum <= 0) or (AFPSDen <= 0) then
        begin
          AError := 'invalid frame rate for video input';
          Exit;
        end;
      if not ReadWholeFile(AVideoFile, videoData, err) then
        begin
          AError := err;
          Exit;
        end;
      if not AccessUnitsFromAnnexB(videoData, vcodec, vpriv, vw, vh, vf, err) then
        begin
          AError := 'video parse error: ' + err;
          Exit;
        end;
    end;
  if hasAudio then
    begin
      if not ReadWholeFile(AAudioFile, audioData, err) then
        begin
          AError := err;
          Exit;
        end;
      acodec := AAudioCodec;
      if acodec = ckUnknown then
        acodec := DetectRawAudioCodec(audioData);
      if acodec = ckUnknown then
        begin
          AError := 'cannot detect raw audio codec (MP3/AAC ADTS/FLAC/Opus ZPK)';
          Exit;
        end;
      if (AFormat = cfFLAC) and (acodec <> ckFLAC) then
        begin
          AError := 'FLAC container requires raw FLAC audio input';
          Exit;
        end;
      aclass := FindAudioCodec(acodec);
      if aclass = nil then
        begin
          AError := 'unsupported audio codec: ' + CodecKindName(acodec);
          Exit;
        end;
      if not aclass.ParseRawStreamEx(audioData, aFrameSet, aDurs, ainfo, err) then
        begin
          AError := 'audio parse error: ' + err;
          Exit;
        end;
      if Length(aFrameSet) = 0 then
        begin
          AError := 'audio input contains no frames';
          Exit;
        end;
      if Length(aDurs) <> Length(aFrameSet) then
        begin
          SetLength(aDurs, Length(aFrameSet));
          for ai := 0 to High(aDurs) do
            aDurs[ai] := ainfo.FrameSamples;
        end;
      for ai := 0 to High(aDurs) do
        if aDurs[ai] <= 0 then
          aDurs[ai] := Integer(aclass.AudioFrameDurationTicksForPrivate(
            ainfo.SampleRate, ainfo.CodecPrivate));
    end;
  wr := TContainerWriter.Create(AFormat, AOutputFile);
  try
    if hasVideo then
      if not wr.SetVideoTrack(vcodec, vw, vh, AFPSNum, AFPSDen, vpriv) then
        begin
          AError := wr.LastError;
          Exit;
        end;
    if hasAudio then
      if not wr.SetAudioTrack(aclass, ainfo.SampleRate, ainfo.Channels,
        ainfo.BitrateKbps, ainfo.CodecPrivate) then
        begin
          AError := wr.LastError;
          Exit;
        end;
    vi := 0;
    ai := 0;
    aPts := 0;
    while (vi < Length(vf)) or (ai < Length(aFrameSet)) do
      begin
        vTime := 1.0e18;
        aTime := 1.0e18;
        if vi < Length(vf) then
          vTime := (1.0 * vi * AFPSDen) / AFPSNum;
        if ai < Length(aFrameSet) then
          aTime := (1.0 * aPts) / ainfo.SampleRate;
        if (vi < Length(vf)) and ((ai >= Length(aFrameSet)) or (vTime <= aTime)) then
          begin
            vp := nil;
            if Length(vf[vi].Data) > 0 then
              vp := @vf[vi].Data[0];
            if not wr.AddVideoFrame(vp, Length(vf[vi].Data), vf[vi].IsKey) then
              begin
                AError := wr.LastError;
                Exit;
              end;
            Inc(vi);
          end
        else
          begin
            aDur := aDurs[ai];
            ap := nil;
            if Length(aFrameSet[ai]) > 0 then
              ap := @aFrameSet[ai][0];
            if not wr.AddAudioSample(ap, Length(aFrameSet[ai]), aPts, aDur) then
              begin
                AError := wr.LastError;
                Exit;
              end;
            Inc(aPts, aDur);
            Inc(ai);
          end;
      end;
    if not wr.Finish then
      begin
        AError := wr.LastError;
        Exit;
      end;
    Result := True;
  finally
    wr.Free;
  end;
end;

function ContainerMuxRawFiles(AFormat: TContainerFormat;
  const AVideoFile, AAudioFile, AOutputFile: string;
  AFPSNum: Integer; AFPSDen: Integer; out AError: string): Boolean;
begin
  Result := ContainerMuxRawFilesEx(AFormat, AVideoFile, AAudioFile,
    AOutputFile, AFPSNum, AFPSDen, ckUnknown, AError);
end;

function ContainerDemuxFile(const AInputFile, AOutputVideoFile,
  AOutputAudioFile: string; out AError: string): Boolean;
var
  rd: TContainerReader;
  i, videoIdx, audioIdx: Integer;
  ti: TContainerTrackInfo;
  data: PByte;
  dataSize: Int64;
  videoOut, audioOut: TByteBuffer;
  nalLen, hdrLen: Integer;
  hdr: array[0..6] of Byte;
  b4: array[0..3] of Byte;
  j: Integer;
  err: string;
begin
  Result := False;
  AError := '';
  if (AOutputVideoFile = '') and (AOutputAudioFile = '') then
    begin
      AError := 'at least one output path is required';
      Exit;
    end;
  rd := TContainerReader.Create;
  videoOut := nil;
  audioOut := nil;
  try
    if not rd.OpenFile(AInputFile) then
      begin
        AError := rd.LastError;
        Exit;
      end;
    videoIdx := -1;
    audioIdx := -1;
    for i := 0 to rd.TrackCount - 1 do
      begin
        ti := rd.TrackInfo(i);
        if (ti.Kind = tkVideo) and IsSupportedVideoCodec(ti.Codec) and
          (videoIdx < 0) then
          videoIdx := i
        else if (ti.Kind = tkAudio) and IsSupportedAudioCodec(ti.Codec) and
          (audioIdx < 0) then
          audioIdx := i;
      end;
    if (AOutputVideoFile <> '') and (videoIdx < 0) then
      begin
        AError := 'container has no supported H.264/H.265 video track';
        Exit;
      end;
    if (AOutputAudioFile <> '') and (audioIdx < 0) then
      begin
        AError := 'container has no supported audio track';
        Exit;
      end;
    if videoIdx >= 0 then
      begin
        ti := rd.TrackInfo(videoIdx);
        videoOut := TByteBuffer.Create;
        if not AppendCodecPrivateAnnexB(videoOut, ti.Codec, ti.CodecPrivate,
          nalLen) then
          begin
            AError := 'video track has no valid avcC/hvcC parameter sets';
            Exit;
          end;
        for j := 0 to rd.SampleCount(videoIdx) - 1 do
          begin
            if not rd.ReadSample(videoIdx, j, data, dataSize) then
              begin
                AError := rd.LastError;
                Exit;
              end;
            if not AppendSampleAnnexB(videoOut, data, dataSize, nalLen) then
              begin
                AError := 'failed to convert video sample to Annex-B';
                Exit;
              end;
          end;
      end;
    if audioIdx >= 0 then
      begin
        audioOut := TByteBuffer.Create;
        ti := rd.TrackInfo(audioIdx);
        if ti.Codec = ckFLAC then
          begin
            if Length(ti.CodecPrivate) >= 42 then
              audioOut.AddBytes(ti.CodecPrivate);
          end;
        for j := 0 to rd.SampleCount(audioIdx) - 1 do
          begin
            if not rd.ReadSample(audioIdx, j, data, dataSize) then
              begin
                AError := rd.LastError;
                Exit;
              end;
            if dataSize <= 0 then
              Continue;
            case ti.Codec of
              ckAAC:
                begin
                  if dataSize > High(Integer) - 7 then
                    begin
                      AError := 'AAC sample is too large';
                      Exit;
                    end;
                  hdrLen := AACWriteADTSHeader(ti.SampleRate, ti.Channels,
                    Integer(dataSize), @hdr[0]);
                  if hdrLen <> 7 then
                    begin
                      AError := 'failed to build ADTS header';
                      Exit;
                    end;
                  audioOut.AddRaw(hdr[0], 7);
                  audioOut.AddMemory(data, dataSize);
                end;
              ckOpus:
                begin
                  if dataSize > High(LongWord) then
                    begin
                      AError := 'Opus packet is too large';
                      Exit;
                    end;
                  b4[0] := Byte(dataSize and $FF);
                  b4[1] := Byte((dataSize shr 8) and $FF);
                  b4[2] := Byte((dataSize shr 16) and $FF);
                  b4[3] := Byte((dataSize shr 24) and $FF);
                  audioOut.AddRaw(b4[0], 4);
                  audioOut.AddMemory(data, dataSize);
                end;
            else
              audioOut.AddMemory(data, dataSize);
            end;
          end;
      end;
    if AOutputVideoFile <> '' then
      begin
        if not WriteWholeBuffer(AOutputVideoFile, videoOut, err) then
          begin
            AError := err;
            Exit;
          end;
      end;
    if AOutputAudioFile <> '' then
      begin
        if not WriteWholeBuffer(AOutputAudioFile, audioOut, err) then
          begin
            AError := err;
            Exit;
          end;
      end;
    Result := True;
  finally
    audioOut.Free;
    videoOut.Free;
    rd.Free;
  end;
end;

end.
