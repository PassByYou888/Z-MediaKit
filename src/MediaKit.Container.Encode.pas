unit MediaKit.Container.Encode;

{ High-level encode-into-container pipeline for Z.Container.

  This is an optional layer on top of the container muxers. It owns no new
  file-format syntax: every encoded video access unit and audio frame is fed
  to TContainerWriter, so MP4 and Matroska share the same codec-neutral path.

  Video:
    TContainerVideoEncoder is the abstract base; TH264VideoEncoder and
    TH265VideoEncoder drive the native Z.h264 / Z.h265 writers and project
    their newest tuning surfaces (including slice-parallel ThreadCount,
    AutoThreads, MultithreadEnabled and all codec-specific quality/deblock
    parameters) into the encoded samples and avcC/hvcC private data.

  Audio:
    TContainerAudioEncoder is the abstract base; MP3, AAC, FLAC and Opus
    encoders are descendants. Each produces container-ready frames plus
    canonical codec private data (AAC AudioSpecificConfig, FLAC STREAMINFO,
    OpusHead).

  TContainerEncoder interleaves audio frames and video frames by timestamp
  while writing; call LoadAudio before AddVideoFrame (or for audio-only use
  LoadAudio + Finish). } 

{$DEFINE FPC_DELPHI_MODE}
{$I ..\dep\Z.Define.inc}
{$POINTERMATH ON}

interface

uses
  SysUtils, Classes, Math, SyncObjs, Z.Core,
  MediaKit.Container.Types, MediaKit.Container.Codec, MediaKit.Container,
  Z.MemoryRaster,
  Z.h264.Writer, Z.h265.Writer,
  Z.MP3, Z.MP3.Types, Z.MP3.Encoder,
  Z.AAC, Z.AAC.Encoder,
  Z.FLAC, Z.FLAC.Types, Z.FLAC.Encoder, Z.FLAC.Metadata,
  Z.Opus, Z.Opus.Types;

const
  CONTAINER_WORKER_WAIT_INFINITE = Cardinal($FFFFFFFF);

type
  TContainerVideoEncodeSettings = record
    Codec: TCodecKind;             // ckH264 or ckH265
    Width, Height: Integer;
    FPSNum, FPSDen: Integer;
    QParam: Integer;
    Gop: Integer;
    { H.264 tuning }
    AnalysisLevel: Integer;
    SubpixelMELevel: Integer;
    NumReferenceFrames: Integer;
    ChromaQParamOffset: Integer;
    LoopFilterEnabled: Boolean;
    AdaptiveQuant: Boolean;
    FilterThreadEnabled: Boolean;
    IgnoreChroma: Boolean;
    ABRBitrate: Integer;
    TotalFrames: Int64;
    { H.265 tuning }
    DeblockingBetaOffsetDiv2: Integer;
    DeblockingTcOffsetDiv2: Integer;
    CbQpOffset: Integer;
    CrQpOffset: Integer;
    PpsInitQpMinus26: Integer;
    KeyPictureNalType: Integer;
    { Shared slice-parallel threading }
    ThreadCount: Integer;          // 1 = single, >1 = fixed slices, 0 = auto
    AutoThreads: Boolean;
    MultithreadEnabled: Boolean;
  end;

  TContainerAudioEncodeSettings = record
    Codec: TCodecKind;             // ckMP3, ckAAC, ckFLAC, ckOpus
    SampleRate: Integer;
    Channels: Integer;
    BitrateKbps: Integer;
    { FLAC }
    FLACCompressionLevel: Integer; // 0..8, default 5
    FLACBlockSize: Integer;        // 0 selects codec default (4096)
    FLACBitsPerSample: Integer;    // 8/16/24, default 16
    { Opus }
    OpusFrameSamples: Integer;     // 120/240/480/960 (2.5/5/10/20 ms)
    OpusBandwidth: Integer;        // Z.Opus bandwidth constant, default fullband
  end;

  TContainerVideoEncoder = class abstract
  protected
    FSettings: TContainerVideoEncodeSettings;
    FCodecPrivate: TBytes;
    FParam1, FParam2, FParam3: TBytes;
    FLastError: string;
    FStream: TCore_MemoryStream;
    FLastSize: Int64;
    procedure ResetState;
    function ExtractFrameFromDelta(out ASample: TBytes; out AIsKey: Boolean): Boolean;
  public
    constructor Create; virtual;
    destructor Destroy; override;
    function Open(const ASettings: TContainerVideoEncodeSettings): Boolean; virtual; abstract;
    function EncodeFrame(ARaster: TMRaster; out ASample: TBytes;
      out AIsKey: Boolean): Boolean; virtual; abstract;
    property CodecKind: TCodecKind read FSettings.Codec;
    property CodecPrivate: TBytes read FCodecPrivate;
    property Width: Integer read FSettings.Width;
    property Height: Integer read FSettings.Height;
    property FPSNum: Integer read FSettings.FPSNum;
    property FPSDen: Integer read FSettings.FPSDen;
    property LastError: string read FLastError;
  end;

  TH264ContainerVideoEncoder = class(TContainerVideoEncoder)
  private
    FWriter: TH264_Writer;
  public
    destructor Destroy; override;
    function Open(const ASettings: TContainerVideoEncodeSettings): Boolean; override;
    function EncodeFrame(ARaster: TMRaster; out ASample: TBytes;
      out AIsKey: Boolean): Boolean; override;
  end;

  TH265ContainerVideoEncoder = class(TContainerVideoEncoder)
  private
    FWriter: TH265_Writer;
  public
    destructor Destroy; override;
    function Open(const ASettings: TContainerVideoEncodeSettings): Boolean; override;
    function EncodeFrame(ARaster: TMRaster; out ASample: TBytes;
      out AIsKey: Boolean): Boolean; override;
  end;

  { Small stream shim used by the streaming FLAC encoder: keeps the normal
    in-memory stream state and captures each encoded frame written after the
    file header so the container can emit frames as they are produced. }
  TFLACCaptureStream = class(TCore_Stream)
  private
    FMemory: TCore_MemoryStream;
    FCapture: Boolean;
    FFrameList: TBytesArray;
    FFrameCount: Integer;
  public
    constructor Create;
    destructor Destroy; override;
    function Read(var Buffer; Count: Longint): Longint; override;
    function Write(const Buffer; Count: Longint): Longint; override;
    function Seek(const Offset: Int64; Origin: TSeekOrigin): Int64; override;
    procedure CaptureEnabled(AValue: Boolean);
    procedure DrainFrames(out AFrames: TBytesArray);
    function HeaderBytes: TBytes;
  end;

  TContainerAudioEncoder = class abstract
  protected
    FSettings: TContainerAudioEncodeSettings;
    FCodecClass: TContainerAudioCodecClass;
    FCodecPrivate: TBytes;
    FFrames: TBytesArray;
    FDurations: TArray<Integer>;
    FInfo: TContainerAudioStreamInfo;
    FLastError: string;
    FStreamStarted: Boolean;
    FStreamEnded: Boolean;
    FStreamTotalFrames: Int64;
    function LoadRawEncoded(const ARaw: TBytes): Boolean;
    function AppendRawEncoded(const ARaw: TBytes): Boolean;
    procedure BeginStreamInfo(ACodec: TCodecKind; ASampleRate, AChannels,
      ABitrateKbps, ABitsPerSample, AFrameSamples: Integer;
      const ACodecPrivate: TBytes);
    procedure AppendStreamFrame(const AData: TBytes; ADuration: Integer);
  public
    constructor Create(const ASettings: TContainerAudioEncodeSettings); virtual;
    destructor Destroy; override;
    function EncodePcm(const APcm: PSingle; AFrames: Integer): Boolean; virtual; abstract;
    { Incremental streaming interface used by the audio worker thread. }
    function StartStream: Boolean; virtual; abstract;
    function EncodePcmChunk(const APcm: PSingle; AFrames: Integer): Boolean; virtual; abstract;
    function FinishStream: Boolean; virtual; abstract;
    procedure ClearFrames;
    property Codec: TCodecKind read FSettings.Codec;
    property SampleRate: Integer read FInfo.SampleRate;
    property Channels: Integer read FInfo.Channels;
    property BitrateKbps: Integer read FInfo.BitrateKbps;
    property CodecPrivate: TBytes read FCodecPrivate;
    property FrameCount: Integer read FInfo.FrameCount;
    property Info: TContainerAudioStreamInfo read FInfo;
    property LastError: string read FLastError;
    function FrameDuration(AIndex: Integer): Integer;
    function Frame(AIndex: Integer): TBytes;
  end;

  TMP3ContainerAudioEncoder = class(TContainerAudioEncoder)
  private
    FEncoder: TMP3Encoder;
    FPendingPcm: TArray<Single>;
    FPendingFrames: Integer;
    FScratch: TCore_MemoryStream;
    function EmitStreamPcm(APcm: PSingle; AFrames: Integer): Boolean;
  public
    destructor Destroy; override;
    function EncodePcm(const APcm: PSingle; AFrames: Integer): Boolean; override;
    function StartStream: Boolean; override;
    function EncodePcmChunk(const APcm: PSingle; AFrames: Integer): Boolean; override;
    function FinishStream: Boolean; override;
  end;

  TAACContainerAudioEncoder = class(TContainerAudioEncoder)
  private
    FEncoder: TAACEncoder;
    FScratch: TCore_MemoryStream;
  public
    destructor Destroy; override;
    function EncodePcm(const APcm: PSingle; AFrames: Integer): Boolean; override;
    function StartStream: Boolean; override;
    function EncodePcmChunk(const APcm: PSingle; AFrames: Integer): Boolean; override;
    function FinishStream: Boolean; override;
  end;

  TFLACContainerAudioEncoder = class(TContainerAudioEncoder)
  private
    FEncoder: TFLACEncoder;
    FSink: TFLACCaptureStream;
    FBlockSize: Integer;
    FSubmittedSamples: Int64;
    FEmittedSamples: Int64;
    procedure DrainSinkFrames;
  public
    destructor Destroy; override;
    function EncodePcm(const APcm: PSingle; AFrames: Integer): Boolean; override;
    function StartStream: Boolean; override;
    function EncodePcmChunk(const APcm: PSingle; AFrames: Integer): Boolean; override;
    function FinishStream: Boolean; override;
  end;

  TOpusContainerAudioEncoder = class(TContainerAudioEncoder)
  private
    FEncoder: TOpusEncoder;
    FPendingPcm: TArray<Single>;
    FPendingFrames: Integer;
    FFrameSamples: Integer;
    function EmitOpusFrame(APcm: PSingle; ACount: Integer): Boolean;
  public
    destructor Destroy; override;
    function EncodePcm(const APcm: PSingle; AFrames: Integer): Boolean; override;
    function StartStream: Boolean; override;
    function EncodePcmChunk(const APcm: PSingle; AFrames: Integer): Boolean; override;
    function FinishStream: Boolean; override;
  end;

  TContainerVideoOutputItem = record
    Sample: TBytes;
    IsKey: Boolean;
    Tag: Int64;
  end;

  TContainerAudioOutputItem = record
    Frame: TBytes;
    Duration: Integer;
    Tag: Int64;
  end;

  TContainerVideoEncodedEvent = procedure(Sender: TObject; const ASample: TBytes;
    AIsKey: Boolean; ATag: Int64) of object;
  TContainerAudioEncodedEvent = procedure(Sender: TObject; const AFrame: TBytes;
    ADuration: Integer; ATag: Int64) of object;

  { Shared queue / pause / resume / graceful-close plumbing for the two
    container encode worker threads. The worker owns its codec encoder and
    performs all codec calls on its own thread. }
  TContainerEncodeWorkerBase = class(TThread)
  protected
    FLock: TCriticalSection;
    FDataEvent, FResumeEvent, FPauseEvent, FDrainedEvent, FOutputEvent,
    FReadyEvent: TSimpleEvent;
    FJobs: TList;
    FPaused, FClosing, FWorking, FInitialized, FFatal, FThreadDone,
    FStarted: Boolean;
    FLastError: string;
    procedure SetError(const AMessage: string);
    procedure Fail(const AMessage: string);
    procedure StartWorker;
    function OpenWorker: Boolean; virtual; abstract;
    procedure FinalizeWorker; virtual;
    procedure CloseWorker; virtual;
    procedure ProcessJob(AJob: TObject); virtual; abstract;
    procedure FreeJob(AJob: TObject); virtual; abstract;
    procedure Execute; override;
  public
    constructor Create;
    destructor Destroy; override;
    function Opened: Boolean;
    function LastError: string;
    function Exited: Boolean;
    function PendingJobs: Integer;
    procedure Pause;
    procedure Resume;
    function WaitIdle(ATimeoutMs: Cardinal = CONTAINER_WORKER_WAIT_INFINITE): Boolean;
    procedure Close;
  end;

  { Dedicated video encode thread: callers submit raster snapshots, the worker
    clones/encodes them on its own thread and publishes encoded samples. }
  TContainerVideoEncodeWorker = class(TContainerEncodeWorkerBase)
  private
    FSettings: TContainerVideoEncodeSettings;
    FEncoder: TContainerVideoEncoder;
    FCodecPrivate: TBytes;
    FCodecPrivateReady: Boolean;
    FCodecEvent: TSimpleEvent;
    FOutputs: TList;
    FSubmittedFrames, FProcessedFrames: Int64;
    FOnFrame: TContainerVideoEncodedEvent;
  protected
    function OpenWorker: Boolean; override;
    procedure CloseWorker; override;
    procedure ProcessJob(AJob: TObject); override;
    procedure FreeJob(AJob: TObject); override;
  public
    constructor Create(const ASettings: TContainerVideoEncodeSettings);
    destructor Destroy; override;
    function SubmitRaster(ARaster: TMRaster; ATag: Int64 = 0): Boolean;
    function TryGetFrame(out ASample: TBytes; out AIsKey: Boolean;
      out ATag: Int64): Boolean;
    function WaitFrame(out ASample: TBytes; out AIsKey: Boolean;
      out ATag: Int64;
      ATimeoutMs: Cardinal = CONTAINER_WORKER_WAIT_INFINITE): Boolean;
    function TryGetCodecPrivate(out AData: TBytes): Boolean;
    function WaitCodecPrivate(out AData: TBytes;
      ATimeoutMs: Cardinal = CONTAINER_WORKER_WAIT_INFINITE): Boolean;
    property Encoder: TContainerVideoEncoder read FEncoder;
    property OnFrame: TContainerVideoEncodedEvent read FOnFrame write FOnFrame;
    property SubmittedFrames: Int64 read FSubmittedFrames;
    property ProcessedFrames: Int64 read FProcessedFrames;
  end;

  { Dedicated audio encode thread: callers submit PCM chunks, the worker owns
    the codec encoder state, emits encoded frames and flushes the tail on close. }
  TContainerAudioEncodeWorker = class(TContainerEncodeWorkerBase)
  private
    FSettings: TContainerAudioEncodeSettings;
    FEncoder: TContainerAudioEncoder;
    FStreamInfo: TContainerAudioStreamInfo;
    FInfoReady: Boolean;
    FOutputs: TList;
    FSubmittedChunks, FProducedFrames: Int64;
    FOnFrame: TContainerAudioEncodedEvent;
    procedure CollectNewFrames(const ATag: Int64);
  protected
    function OpenWorker: Boolean; override;
    procedure FinalizeWorker; override;
    procedure CloseWorker; override;
    procedure ProcessJob(AJob: TObject); override;
    procedure FreeJob(AJob: TObject); override;
  public
    constructor Create(const ASettings: TContainerAudioEncodeSettings);
    destructor Destroy; override;
    function SubmitPcm(const APcm: PSingle; AFrames: Integer;
      ATag: Int64 = 0): Boolean;
    function TryGetFrame(out AFrame: TBytes; out ADuration: Integer;
      out ATag: Int64): Boolean;
    function WaitFrame(out AFrame: TBytes; out ADuration: Integer;
      out ATag: Int64;
      ATimeoutMs: Cardinal = CONTAINER_WORKER_WAIT_INFINITE): Boolean;
    function TryGetStreamInfo(out AInfo: TContainerAudioStreamInfo): Boolean;
    property Encoder: TContainerAudioEncoder read FEncoder;
    property OnFrame: TContainerAudioEncodedEvent read FOnFrame write FOnFrame;
    property SubmittedChunks: Int64 read FSubmittedChunks;
    property ProducedFrames: Int64 read FProducedFrames;
  end;

  TContainerEncoder = class
  private
    FWriter: TContainerWriter;
    FVideoWorker: TContainerVideoEncodeWorker;
    FAudioWorker: TContainerAudioEncodeWorker;
    FVideoSettings: TContainerVideoEncodeSettings;
    FAudioSettings: TContainerAudioEncodeSettings;
    FVideoTrackSet: Boolean;
    FAudioTrackSet: Boolean;
    FVideoFramesWritten: Int64;
    FVideoSubmitted: Int64;
    FAudioFramesWritten: Int64;
    FAudioPts: Int64;
    FAudioSampleRate: Integer;
    FHasPendingVideo: Boolean;
    FHasPendingAudio: Boolean;
    FPendingVideo: TContainerVideoOutputItem;
    FPendingAudio: TContainerAudioOutputItem;
    FFinished: Boolean;
    FLastError: string;
    function GetVideoEncoder: TContainerVideoEncoder;
    function GetAudioEncoder: TContainerAudioEncoder;
    function CheckWorkers: Boolean;
    function PeekVideo: Boolean;
    function PeekAudio: Boolean;
    function WritePendingAudio: Boolean;
    function DrainAllAvailableAudio: Boolean;
    function DrainOutputs(ADrainAll: Boolean): Boolean;
  public
    constructor Create(AFormat: TContainerFormat; const AOutputFile: string);
    destructor Destroy; override;
    function LoadAudio(const ASettings: TContainerAudioEncodeSettings;
      const APcm: PSingle; AFrames: Integer): Boolean;
    function OpenAudio(const ASettings: TContainerAudioEncodeSettings): Boolean;
    function AddAudioPcm(const APcm: PSingle; AFrames: Integer;
      ATag: Int64 = 0): Boolean;
    function CloseAudio: Boolean;
    procedure PauseAudio;
    procedure ResumeAudio;
    function OpenVideo(const ASettings: TContainerVideoEncodeSettings): Boolean;
    function AddVideoFrame(ARaster: TMRaster): Boolean;
    function CloseVideo: Boolean;
    function CloseThreads: Boolean;
    procedure PauseVideo;
    procedure ResumeVideo;
    procedure Pause;
    procedure Resume;
    function Pump: Boolean;
    function Finish: Boolean;
    property LastError: string read FLastError;
    property VideoWorker: TContainerVideoEncodeWorker read FVideoWorker;
    property AudioWorker: TContainerAudioEncodeWorker read FAudioWorker;
    property VideoEncoder: TContainerVideoEncoder read GetVideoEncoder;
    property AudioEncoder: TContainerAudioEncoder read GetAudioEncoder;
    property VideoFramesWritten: Int64 read FVideoFramesWritten;
    property AudioFramesWritten: Int64 read FAudioFramesWritten;
  end;

function DefaultContainerVideoEncodeSettings(ACodec: TCodecKind):
  TContainerVideoEncodeSettings;
function DefaultContainerAudioEncodeSettings(ACodec: TCodecKind;
  ASampleRate, AChannels, ABitrateKbps: Integer): TContainerAudioEncodeSettings;
function CreateContainerVideoEncoder(ACodec: TCodecKind): TContainerVideoEncoder;
function CreateContainerAudioEncoder(const ASettings: TContainerAudioEncodeSettings):
  TContainerAudioEncoder;

implementation

function RawBytesPtr(const AData: TBytes): PByte;
begin
  if Length(AData) > 0 then
    Result := @AData[0]
  else
    Result := nil;
end;

procedure WriteBE32(var Dst: TBytes; Offset: Integer; Value: LongWord);
begin
  Dst[Offset] := Byte((Value shr 24) and $FF);
  Dst[Offset + 1] := Byte((Value shr 16) and $FF);
  Dst[Offset + 2] := Byte((Value shr 8) and $FF);
  Dst[Offset + 3] := Byte(Value and $FF);
end;

function PtrAt(const Buf: PSingle; AIndex: Int64): PSingle;
begin
  Result := PSingle(PByte(Buf) + AIndex * SizeOf(Single));
end;

function DefaultContainerVideoEncodeSettings(ACodec: TCodecKind):
  TContainerVideoEncodeSettings;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Codec := ACodec;
  Result.Width := 0;
  Result.Height := 0;
  Result.FPSNum := 30;
  Result.FPSDen := 1;
  Result.QParam := 26;
  if ACodec = ckH265 then
    begin
      Result.Gop := 1;
      Result.KeyPictureNalType := 19; // IDR_W_RADL
      Result.LoopFilterEnabled := False;
    end
  else
    begin
      Result.Gop := 30;
      Result.AnalysisLevel := 2;
      Result.SubpixelMELevel := 3;
      Result.NumReferenceFrames := 1;
      Result.LoopFilterEnabled := False;
      Result.AdaptiveQuant := True;
    end;
  Result.ThreadCount := 0;       // auto
  Result.AutoThreads := True;
  Result.MultithreadEnabled := True;
end;

function DefaultContainerAudioEncodeSettings(ACodec: TCodecKind;
  ASampleRate, AChannels, ABitrateKbps: Integer): TContainerAudioEncodeSettings;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Codec := ACodec;
  Result.SampleRate := ASampleRate;
  Result.Channels := AChannels;
  Result.BitrateKbps := ABitrateKbps;
  Result.FLACCompressionLevel := 5;
  Result.FLACBlockSize := 0;
  Result.FLACBitsPerSample := 16;
  Result.OpusFrameSamples := 960;
  if ACodec = ckOpus then
    Result.SampleRate := 48000;
  if ACodec = ckOpus then
    Result.OpusBandwidth := 1105; // OPUS_BANDWIDTH_FULLBAND
end;

{ TContainerVideoEncoder }

constructor TContainerVideoEncoder.Create;
begin
  inherited Create;
  FLastError := '';
  FLastSize := 0;
end;

destructor TContainerVideoEncoder.Destroy;
begin
  FStream.Free;
  inherited Destroy;
end;

procedure TContainerVideoEncoder.ResetState;
begin
  FCodecPrivate := nil;
  FParam1 := nil;
  FParam2 := nil;
  FParam3 := nil;
  FLastSize := 0;
  if FStream <> nil then
    begin
      FStream.Clear;
      FStream.Position := 0;
    end;
end;

function TContainerVideoEncoder.ExtractFrameFromDelta(out ASample: TBytes;
  out AIsKey: Boolean): Boolean;
var
  delta, nals: TBytes;
  list: TAnnexBNalArray;
  i, typ, need, p: Integer;
  keep: Boolean;
  nalsArray: TAnnexBNalArray;
begin
  Result := False;
  ASample := nil;
  AIsKey := False;
  if FStream = nil then
    begin
      FLastError := 'internal video stream is nil';
      Exit;
    end;
  if FStream.Size <= FLastSize then
    begin
      FLastError := 'video encoder produced no data for this frame';
      Exit;
    end;
  SetLength(delta, FStream.Size - FLastSize);
  FStream.Position := FLastSize;
  FStream.ReadBuffer(delta[0], Length(delta));
  FLastSize := FStream.Size;
  nalsArray := SplitAnnexB(delta);
  if Length(nalsArray) = 0 then
    begin
      FLastError := 'video encoder emitted no NAL units';
      Exit;
    end;
  for i := 0 to Length(nalsArray) - 1 do
    begin
      typ := -1;
      if FSettings.Codec = ckH264 then
        typ := H264NalType(nalsArray[i].Data)
      else if FSettings.Codec = ckH265 then
        typ := H265NalType(nalsArray[i].Data);
      keep := True;
      if FSettings.Codec = ckH264 then
        begin
          if typ = 7 then
            begin
              FParam1 := nalsArray[i].Data;
              keep := False;
            end
          else if typ = 8 then
            begin
              FParam2 := nalsArray[i].Data;
              keep := False;
            end
          else if typ = 9 then
            keep := False { access unit delimiter }
          else if typ = 5 then
            AIsKey := True;
        end
      else
        begin
          if typ = 32 then
            begin
              FParam1 := nalsArray[i].Data;
              keep := False;
            end
          else if typ = 33 then
            begin
              FParam2 := nalsArray[i].Data;
              keep := False;
            end
          else if typ = 34 then
            begin
              FParam3 := nalsArray[i].Data;
              keep := False;
            end
          else if typ = 35 then
            keep := False { access unit delimiter }
          else if (typ >= 16) and (typ <= 23) then
            AIsKey := True;
        end;
      if keep and (Length(nalsArray[i].Data) > 0) then
        begin
          p := Length(ASample);
          SetLength(ASample, p + 4 + Length(nalsArray[i].Data));
          WriteBE32(ASample, p, LongWord(Length(nalsArray[i].Data)));
          CopyPtr(@nalsArray[i].Data[0], @ASample[p + 4], Length(nalsArray[i].Data));
        end;
    end;
  if Length(ASample) = 0 then
    begin
      FLastError := 'video encoder emitted only parameter sets';
      Exit;
    end;
  if Length(FCodecPrivate) = 0 then
    begin
      if FSettings.Codec = ckH264 then
        begin
          if (Length(FParam1) > 0) and (Length(FParam2) > 0) then
            FCodecPrivate := BuildAVCC(FParam1, FParam2);
        end
      else if FSettings.Codec = ckH265 then
        begin
          if (Length(FParam1) > 0) and (Length(FParam2) > 0) and
            (Length(FParam3) > 0) then
            FCodecPrivate := BuildHEVCC(FParam1, FParam2, FParam3);
        end;
    end;
  if Length(FCodecPrivate) = 0 then
    begin
      FLastError := 'video encoder did not emit required parameter sets';
      Exit;
    end;
  Result := True;
end;

{ TH264ContainerVideoEncoder }

destructor TH264ContainerVideoEncoder.Destroy;
begin
  FWriter.Free;
  inherited Destroy;
end;

function TH264ContainerVideoEncoder.Open(
  const ASettings: TContainerVideoEncodeSettings): Boolean;
var
  fpsInt: Integer;
begin
  Result := False;
  FSettings := ASettings;
  FLastError := '';
  if FSettings.Codec <> ckH264 then
    begin
      FLastError := 'H.264 encoder requires Codec=ckH264';
      Exit;
    end;
  if (FSettings.Width <= 0) or (FSettings.Height <= 0) or
    (FSettings.FPSNum <= 0) or (FSettings.FPSDen <= 0) then
    begin
      FLastError := 'invalid video geometry or frame rate';
      Exit;
    end;
  ResetState;
  FStream := TCore_MemoryStream.Create;
  FWriter := TH264_Writer.Create(FStream);
  FWriter.Gop := FSettings.Gop;
  FWriter.QParam := FSettings.QParam;
  FWriter.AnalysisLevel := FSettings.AnalysisLevel;
  FWriter.SubpixelMELevel := FSettings.SubpixelMELevel;
  FWriter.NumReferenceFrames := FSettings.NumReferenceFrames;
  FWriter.LoopFilterEnabled := FSettings.LoopFilterEnabled;
  FWriter.AdaptiveQuant := FSettings.AdaptiveQuant;
  FWriter.ChromaQParamOffset := FSettings.ChromaQParamOffset;
  FWriter.FilterThreadEnabled := FSettings.FilterThreadEnabled;
  FWriter.IgnoreChroma := FSettings.IgnoreChroma;
  FWriter.ABRBitrate := FSettings.ABRBitrate;
  FWriter.TotalFrames := FSettings.TotalFrames;
  FWriter.AutoThreads := FSettings.AutoThreads;
  if FSettings.ThreadCount > 1 then
    FWriter.ThreadCount := FSettings.ThreadCount;
  if FSettings.MultithreadEnabled and (not FSettings.AutoThreads) and
    (FSettings.ThreadCount <= 1) then
    FWriter.MultithreadEnabled := True;
  fpsInt := Round(FSettings.FPSNum / FSettings.FPSDen);
  if fpsInt <= 0 then fpsInt := 25;
  if not FWriter.OpenH264Codec(FSettings.Width, FSettings.Height, fpsInt,
    FSettings.Gop, 0, FSettings.QParam) then
    begin
      FLastError := 'H.264 open failed: ' + FWriter.LastError;
      Exit;
    end;
  FLastSize := FStream.Size;
  Result := True;
end;

function TH264ContainerVideoEncoder.EncodeFrame(ARaster: TMRaster;
  out ASample: TBytes; out AIsKey: Boolean): Boolean;
begin
  Result := False;
  ASample := nil;
  AIsKey := False;
  if (FWriter = nil) or (not FWriter.Opened) then
    begin
      FLastError := 'H.264 encoder is not open';
      Exit;
    end;
  if (ARaster = nil) or (ARaster.Width <= 0) or (ARaster.Height <= 0) then
    begin
      FLastError := 'input raster is empty';
      Exit;
    end;
  if not FWriter.EncodeRaster(ARaster) then
    begin
      FLastError := 'H.264 encode failed: ' + FWriter.LastError;
      Exit;
    end;
  Result := ExtractFrameFromDelta(ASample, AIsKey);
end;

{ TH265ContainerVideoEncoder }

destructor TH265ContainerVideoEncoder.Destroy;
begin
  FWriter.Free;
  inherited Destroy;
end;

function TH265ContainerVideoEncoder.Open(
  const ASettings: TContainerVideoEncodeSettings): Boolean;
var
  fpsInt: Integer;
begin
  Result := False;
  FSettings := ASettings;
  FLastError := '';
  if FSettings.Codec <> ckH265 then
    begin
      FLastError := 'H.265 encoder requires Codec=ckH265';
      Exit;
    end;
  if (FSettings.Width <= 0) or (FSettings.Height <= 0) or
    (FSettings.FPSNum <= 0) or (FSettings.FPSDen <= 0) then
    begin
      FLastError := 'invalid video geometry or frame rate';
      Exit;
    end;
  ResetState;
  FStream := TCore_MemoryStream.Create;
  FWriter := TH265_Writer.Create(FStream);
  FWriter.Gop := FSettings.Gop;
  FWriter.QParam := FSettings.QParam;
  FWriter.LoopFilterEnabled := FSettings.LoopFilterEnabled;
  FWriter.DeblockingBetaOffsetDiv2 := FSettings.DeblockingBetaOffsetDiv2;
  FWriter.DeblockingTcOffsetDiv2 := FSettings.DeblockingTcOffsetDiv2;
  FWriter.CbQpOffset := FSettings.CbQpOffset;
  FWriter.CrQpOffset := FSettings.CrQpOffset;
  FWriter.PpsInitQpMinus26 := FSettings.PpsInitQpMinus26;
  FWriter.KeyPictureNalType := FSettings.KeyPictureNalType;
  FWriter.AutoThreads := FSettings.AutoThreads;
  if FSettings.ThreadCount > 1 then
    FWriter.ThreadCount := FSettings.ThreadCount;
  if FSettings.MultithreadEnabled and (not FSettings.AutoThreads) and
    (FSettings.ThreadCount <= 1) then
    FWriter.MultithreadEnabled := True;
  fpsInt := Round(FSettings.FPSNum / FSettings.FPSDen);
  if fpsInt <= 0 then fpsInt := 25;
  if not FWriter.OpenH265Codec(FSettings.Width, FSettings.Height, fpsInt,
    FSettings.Gop, 0, FSettings.QParam) then
    begin
      FLastError := 'H.265 open failed: ' + FWriter.LastError;
      Exit;
    end;
  FLastSize := FStream.Size;
  Result := True;
end;

function TH265ContainerVideoEncoder.EncodeFrame(ARaster: TMRaster;
  out ASample: TBytes; out AIsKey: Boolean): Boolean;
begin
  Result := False;
  ASample := nil;
  AIsKey := False;
  if (FWriter = nil) or (not FWriter.Opened) then
    begin
      FLastError := 'H.265 encoder is not open';
      Exit;
    end;
  if (ARaster = nil) or (ARaster.Width <= 0) or (ARaster.Height <= 0) then
    begin
      FLastError := 'input raster is empty';
      Exit;
    end;
  if not FWriter.EncodeRaster(ARaster) then
    begin
      FLastError := 'H.265 encode failed: ' + FWriter.LastError;
      Exit;
    end;
  Result := ExtractFrameFromDelta(ASample, AIsKey);
end;

{ TContainerAudioEncoder }

constructor TContainerAudioEncoder.Create(
  const ASettings: TContainerAudioEncodeSettings);
begin
  inherited Create;
  FSettings := ASettings;
  FCodecClass := FindAudioCodec(FSettings.Codec);
  FillChar(FInfo, SizeOf(FInfo), 0);
  FInfo.Codec := FSettings.Codec;
  FInfo.SampleRate := FSettings.SampleRate;
  FInfo.Channels := FSettings.Channels;
  FInfo.BitrateKbps := FSettings.BitrateKbps;
  FLastError := '';
  FStreamStarted := False;
  FStreamEnded := False;
  FStreamTotalFrames := 0;
end;

destructor TContainerAudioEncoder.Destroy;
begin
  inherited Destroy;
end;

function TContainerAudioEncoder.FrameDuration(AIndex: Integer): Integer;
begin
  if (AIndex >= 0) and (AIndex < Length(FDurations)) and
    (FDurations[AIndex] > 0) then
    Result := FDurations[AIndex]
  else
    Result := FInfo.FrameSamples;
  if Result <= 0 then Result := 1024;
end;

function TContainerAudioEncoder.Frame(AIndex: Integer): TBytes;
begin
  if (AIndex >= 0) and (AIndex < Length(FFrames)) then
    Result := FFrames[AIndex]
  else
    Result := nil;
end;

procedure TContainerAudioEncoder.ClearFrames;
begin
  FFrames := nil;
  FDurations := nil;
  FInfo.FrameCount := 0;
end;

procedure TContainerAudioEncoder.BeginStreamInfo(ACodec: TCodecKind;
  ASampleRate, AChannels, ABitrateKbps, ABitsPerSample, AFrameSamples: Integer;
  const ACodecPrivate: TBytes);
begin
  FFrames := nil;
  FDurations := nil;
  FillChar(FInfo, SizeOf(FInfo), 0);
  FInfo.Valid := True;
  FInfo.Codec := ACodec;
  FInfo.SampleRate := ASampleRate;
  FInfo.Channels := AChannels;
  FInfo.BitrateKbps := ABitrateKbps;
  FInfo.BitsPerSample := ABitsPerSample;
  FInfo.FrameSamples := AFrameSamples;
  FInfo.FrameCount := 0;
  FCodecPrivate := ACodecPrivate;
  FInfo.CodecPrivate := FCodecPrivate;
  FStreamStarted := True;
  FStreamEnded := False;
  FStreamTotalFrames := 0;
end;

procedure TContainerAudioEncoder.AppendStreamFrame(const AData: TBytes;
  ADuration: Integer);
var
  i, dur: Integer;
begin
  if Length(AData) = 0 then
    Exit;
  dur := ADuration;
  if dur <= 0 then dur := FInfo.FrameSamples;
  if dur <= 0 then dur := 1024;
  i := Length(FFrames);
  SetLength(FFrames, i + 1);
  FFrames[i] := AData;
  SetLength(FDurations, i + 1);
  FDurations[i] := dur;
  FInfo.FrameCount := i + 1;
  if FInfo.FrameSamples <= 0 then FInfo.FrameSamples := dur;
  Inc(FStreamTotalFrames);
end;

function TContainerAudioEncoder.LoadRawEncoded(const ARaw: TBytes): Boolean;
var
  info: TContainerAudioStreamInfo;
  err: string;
  i: Integer;
begin
  Result := False;
  if FCodecClass = nil then
    begin
      FLastError := 'audio codec is not supported';
      Exit;
    end;
  if not FCodecClass.ParseRawStreamEx(ARaw, FFrames, FDurations, info, err) then
    begin
      FLastError := 'audio parse failed: ' + err;
      Exit;
    end;
  if Length(FFrames) = 0 then
    begin
      FLastError := 'audio encoder produced no frames';
      Exit;
    end;
  if Length(FDurations) <> Length(FFrames) then
    begin
      SetLength(FDurations, Length(FFrames));
      for i := 0 to High(FDurations) do
        FDurations[i] := info.FrameSamples;
    end;
  for i := 0 to High(FDurations) do
    if FDurations[i] <= 0 then
      FDurations[i] := info.FrameSamples;
  FInfo := info;
  FInfo.FrameCount := Length(FFrames);
  if FInfo.FrameSamples <= 0 then
    FInfo.FrameSamples := FDurations[0];
  FCodecPrivate := info.CodecPrivate;
  FInfo.CodecPrivate := FCodecPrivate;
  if FInfo.BitsPerSample <= 0 then
    FInfo.BitsPerSample := 16;
  FStreamTotalFrames := Length(FFrames);
  Result := True;
end;

function TContainerAudioEncoder.AppendRawEncoded(const ARaw: TBytes): Boolean;
var
  frames: TBytesArray;
  durs: TArray<Integer>;
  info: TContainerAudioStreamInfo;
  err: string;
  i, dur: Integer;
begin
  Result := False;
  if Length(ARaw) = 0 then
    begin
      Result := True;
      Exit;
    end;
  if FCodecClass = nil then
    begin
      FLastError := 'audio codec is not supported';
      Exit;
    end;
  if not FCodecClass.ParseRawStreamEx(ARaw, frames, durs, info, err) then
    begin
      FLastError := 'audio parse failed: ' + err;
      Exit;
    end;
  if Length(frames) = 0 then
    begin
      Result := True;
      Exit;
    end;
  if not FInfo.Valid then
    begin
      FInfo := info;
      FCodecPrivate := info.CodecPrivate;
      FInfo.CodecPrivate := FCodecPrivate;
      if FInfo.BitsPerSample <= 0 then FInfo.BitsPerSample := 16;
    end;
  if (Length(FCodecPrivate) = 0) and (Length(info.CodecPrivate) > 0) then
    begin
      FCodecPrivate := info.CodecPrivate;
      FInfo.CodecPrivate := FCodecPrivate;
    end;
  if FInfo.FrameSamples <= 0 then
    FInfo.FrameSamples := info.FrameSamples;
  if FInfo.BitrateKbps <= 0 then
    FInfo.BitrateKbps := info.BitrateKbps;
  for i := 0 to High(frames) do
    begin
      dur := 0;
      if (i < Length(durs)) and (durs[i] > 0) then
        dur := durs[i]
      else
        dur := info.FrameSamples;
      AppendStreamFrame(frames[i], dur);
    end;
  FInfo.FrameCount := Length(FFrames);
  Result := True;
end;

{ MP3 streaming helpers }

function NormalizeMP3Bitrate(AWanted: Integer): Integer;
const
  L3: array [0 .. 13] of Integer =
    (32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320);
var
  i, best: Integer;
begin
  best := L3[0];
  for i := 0 to 13 do
    if Abs(L3[i] - AWanted) < Abs(best - AWanted) then
      best := L3[i];
  Result := best;
end;

{ TMP3ContainerAudioEncoder }

destructor TMP3ContainerAudioEncoder.Destroy;
begin
  FEncoder.Free;
  FScratch.Free;
  inherited Destroy;
end;

function TMP3ContainerAudioEncoder.EncodePcm(const APcm: PSingle;
  AFrames: Integer): Boolean;
var
  ms: TCore_MemoryStream;
  raw: TBytes;
  err: string;
begin
  Result := False;
  FLastError := '';
  if (AFrames <= 0) or (APcm = nil) then
    begin
      FLastError := 'MP3 encoder requires PCM samples';
      Exit;
    end;
  ms := TCore_MemoryStream.Create;
  try
    if not MP3EncodePcm(APcm, AFrames, FSettings.SampleRate,
      FSettings.Channels, FSettings.BitrateKbps, ms, err) then
      begin
        FLastError := 'MP3 encode failed: ' + err;
        Exit;
      end;
    SetLength(raw, ms.Size);
    if Length(raw) > 0 then
      begin
        ms.Position := 0;
        ms.ReadBuffer(raw[0], Length(raw));
      end;
  finally
    ms.Free;
  end;
  Result := LoadRawEncoded(raw);
end;

function TMP3ContainerAudioEncoder.StartStream: Boolean;
var
  cfg: TMP3EncoderConfig;
  err: string;
begin
  Result := False;
  FLastError := '';
  if FEncoder <> nil then
    begin
      FLastError := 'MP3 stream is already started';
      Exit;
    end;
  FillChar(cfg, SizeOf(cfg), 0);
  cfg.SampleRate := FSettings.SampleRate;
  cfg.Channels := FSettings.Channels;
  cfg.BitrateKbps := NormalizeMP3Bitrate(FSettings.BitrateKbps);
  cfg.WriteInfoFrame := False;
  cfg.VbrTargetSnr := 0;
  FEncoder := TMP3Encoder.Create(cfg, err);
  if (FEncoder = nil) or (not FEncoder.IsValid) then
    begin
      if err = '' then err := 'invalid MP3 encoder configuration';
      FLastError := 'MP3 encoder open failed: ' + err;
      FEncoder.Free;
      FEncoder := nil;
      Exit;
    end;
  FScratch := TCore_MemoryStream.Create;
  FPendingFrames := 0;
  SetLength(FPendingPcm, 0);
  BeginStreamInfo(ckMP3, FSettings.SampleRate, FSettings.Channels,
    cfg.BitrateKbps, 16, 1152, nil);
  Result := True;
end;

function TMP3ContainerAudioEncoder.EmitStreamPcm(APcm: PSingle;
  AFrames: Integer): Boolean;
var
  written: Integer;
  raw: TBytes;
begin
  Result := False;
  FScratch.Clear;
  FScratch.Position := 0;
  written := FEncoder.EncodeAll(APcm, AFrames, FScratch);
  if written <> AFrames then
    begin
      FLastError := Format('MP3 encoder consumed %d of %d frames',
        [written, AFrames]);
      Exit;
    end;
  if FScratch.Size > 0 then
    begin
      SetLength(raw, FScratch.Size);
      FScratch.Position := 0;
      FScratch.ReadBuffer(raw[0], Length(raw));
      if not AppendRawEncoded(raw) then
        Exit;
    end;
  Result := True;
end;

function TMP3ContainerAudioEncoder.EncodePcmChunk(const APcm: PSingle;
  AFrames: Integer): Boolean;
var
  oldCount, totalCount, whole, rem, ch: Integer;
begin
  Result := False;
  FLastError := '';
  if FEncoder = nil then
    begin
      if not StartStream then
        Exit;
    end;
  if (AFrames <= 0) or (APcm = nil) then
    begin
      FLastError := 'MP3 encoder requires PCM samples';
      Exit;
    end;
  ch := FSettings.Channels;
  if ch <= 0 then
    begin
      FLastError := 'MP3 encoder has invalid channel count';
      Exit;
    end;
  oldCount := FPendingFrames;
  totalCount := oldCount + AFrames;
  SetLength(FPendingPcm, totalCount * ch);
  CopyPtr(PtrAt(APcm, 0), @FPendingPcm[oldCount * ch],
    AFrames * ch * SizeOf(Single));
  FPendingFrames := totalCount;
  whole := (FPendingFrames div 1152) * 1152;
  if whole > 0 then
    begin
      if not EmitStreamPcm(@FPendingPcm[0], whole) then
        Exit;
      rem := FPendingFrames - whole;
      if rem > 0 then
        CopyPtr(@FPendingPcm[whole * ch], @FPendingPcm[0],
          rem * ch * SizeOf(Single));
      FPendingFrames := rem;
    end;
  Result := True;
end;

function TMP3ContainerAudioEncoder.FinishStream: Boolean;
begin
  Result := False;
  FLastError := '';
  if FStreamEnded then
    begin
      Result := True;
      Exit;
    end;
  if FEncoder = nil then
    begin
      FLastError := 'MP3 stream was not started';
      Exit;
    end;
  if FPendingFrames > 0 then
    begin
      if not EmitStreamPcm(@FPendingPcm[0], FPendingFrames) then
        Exit;
      FPendingFrames := 0;
      SetLength(FPendingPcm, 0);
    end;
  if FStreamTotalFrames <= 0 then
    begin
      FLastError := 'MP3 encoder produced no frames';
      Exit;
    end;
  FStreamEnded := True;
  Result := True;
end;

{ TAACContainerAudioEncoder }

destructor TAACContainerAudioEncoder.Destroy;
begin
  FEncoder.Free;
  FScratch.Free;
  inherited Destroy;
end;

function TAACContainerAudioEncoder.EncodePcm(const APcm: PSingle;
  AFrames: Integer): Boolean;
var
  ms: TCore_MemoryStream;
  raw: TBytes;
  err: string;
begin
  Result := False;
  FLastError := '';
  if (AFrames <= 0) or (APcm = nil) then
    begin
      FLastError := 'AAC encoder requires PCM samples';
      Exit;
    end;
  ms := TCore_MemoryStream.Create;
  try
    if not AACEncodePcm(APcm, AFrames, FSettings.SampleRate,
      FSettings.Channels, FSettings.BitrateKbps, ms, err) then
      begin
        FLastError := 'AAC encode failed: ' + err;
        Exit;
      end;
    SetLength(raw, ms.Size);
    if Length(raw) > 0 then
      begin
        ms.Position := 0;
        ms.ReadBuffer(raw[0], Length(raw));
      end;
  finally
    ms.Free;
  end;
  Result := LoadRawEncoded(raw);
end;

function TAACContainerAudioEncoder.StartStream: Boolean;
var
  asc: TBytes;
  err: string;
begin
  Result := False;
  FLastError := '';
  if FEncoder <> nil then
    begin
      FLastError := 'AAC stream is already started';
      Exit;
    end;
  FEncoder := TAACEncoder.Create(FSettings.SampleRate, FSettings.Channels,
    FSettings.BitrateKbps);
  if (FEncoder = nil) or (not FEncoder.IsValid) then
    begin
      err := 'invalid AAC encoder configuration';
      if FEncoder <> nil then err := FEncoder.ErrorMessage;
      FLastError := 'AAC encoder open failed: ' + err;
      FEncoder.Free;
      FEncoder := nil;
      Exit;
    end;
  if not AACBuildAudioSpecificConfig(FSettings.SampleRate,
    FSettings.Channels, asc, err) then
    begin
      FLastError := 'AAC config failed: ' + err;
      FEncoder.Free;
      FEncoder := nil;
      Exit;
    end;
  FScratch := TCore_MemoryStream.Create;
  BeginStreamInfo(ckAAC, FSettings.SampleRate, FSettings.Channels,
    FSettings.BitrateKbps, 16, 1024, asc);
  Result := True;
end;

function TAACContainerAudioEncoder.EncodePcmChunk(const APcm: PSingle;
  AFrames: Integer): Boolean;
var
  err: string;
  raw: TBytes;
begin
  Result := False;
  FLastError := '';
  if FEncoder = nil then
    begin
      if not StartStream then
        Exit;
    end;
  if (AFrames <= 0) or (APcm = nil) then
    begin
      FLastError := 'AAC encoder requires PCM samples';
      Exit;
    end;
  FScratch.Clear;
  FScratch.Position := 0;
  if not FEncoder.EncodePcm(APcm, AFrames, FScratch, err) then
    begin
      FLastError := 'AAC encode failed: ' + err;
      Exit;
    end;
  if FScratch.Size > 0 then
    begin
      SetLength(raw, FScratch.Size);
      FScratch.Position := 0;
      FScratch.ReadBuffer(raw[0], Length(raw));
      if not AppendRawEncoded(raw) then
        Exit;
    end;
  Result := True;
end;

function TAACContainerAudioEncoder.FinishStream: Boolean;
var
  err: string;
  raw: TBytes;
begin
  Result := False;
  FLastError := '';
  if FStreamEnded then
    begin
      Result := True;
      Exit;
    end;
  if FEncoder = nil then
    begin
      FLastError := 'AAC stream was not started';
      Exit;
    end;
  FScratch.Clear;
  FScratch.Position := 0;
  if not FEncoder.Finish(FScratch, err) then
    begin
      FLastError := 'AAC finish failed: ' + err;
      Exit;
    end;
  if FScratch.Size > 0 then
    begin
      SetLength(raw, FScratch.Size);
      FScratch.Position := 0;
      FScratch.ReadBuffer(raw[0], Length(raw));
      if not AppendRawEncoded(raw) then
        Exit;
    end;
  if FStreamTotalFrames <= 0 then
    begin
      FLastError := 'AAC encoder produced no frames';
      Exit;
    end;
  FStreamEnded := True;
  Result := True;
end;

{ TFLACCaptureStream }

constructor TFLACCaptureStream.Create;
begin
  inherited Create;
  FMemory := TCore_MemoryStream.Create;
  FCapture := False;
  FFrameCount := 0;
end;

destructor TFLACCaptureStream.Destroy;
begin
  FMemory.Free;
  inherited Destroy;
end;

function TFLACCaptureStream.Read(var Buffer; Count: Longint): Longint;
begin
  Result := FMemory.Read(Buffer, Count);
end;

function TFLACCaptureStream.Write(const Buffer; Count: Longint): Longint;
var
  startPos: Int64;
  data: TBytes;
begin
  startPos := FMemory.Position;
  Result := FMemory.Write(Buffer, Count);
  if FCapture and (Count > 0) and (startPos >= 42) then
    begin
      SetLength(data, Count);
      CopyPtr(Pointer(@Buffer), @data[0], Count);
      if FFrameCount >= Length(FFrameList) then
        SetLength(FFrameList, FFrameCount * 2 + 16);
      FFrameList[FFrameCount] := data;
      Inc(FFrameCount);
    end;
end;

function TFLACCaptureStream.Seek(const Offset: Int64;
  Origin: TSeekOrigin): Int64;
begin
  Result := FMemory.Seek(Offset, Origin);
end;

procedure TFLACCaptureStream.CaptureEnabled(AValue: Boolean);
begin
  FCapture := AValue;
end;

procedure TFLACCaptureStream.DrainFrames(out AFrames: TBytesArray);
var
  i: Integer;
begin
  SetLength(AFrames, FFrameCount);
  for i := 0 to FFrameCount - 1 do
    AFrames[i] := FFrameList[i];
  FFrameCount := 0;
  SetLength(FFrameList, 0);
end;

function TFLACCaptureStream.HeaderBytes: TBytes;
var
  saved: Int64;
begin
  SetLength(Result, 42);
  saved := FMemory.Position;
  FMemory.Position := 0;
  FMemory.ReadBuffer(Result[0], 42);
  FMemory.Position := saved;
end;

{ TFLACContainerAudioEncoder }

destructor TFLACContainerAudioEncoder.Destroy;
begin
  FEncoder.Free;
  FSink.Free;
  inherited Destroy;
end;

function TFLACContainerAudioEncoder.EncodePcm(const APcm: PSingle;
  AFrames: Integer): Boolean;
var
  ms: TCore_MemoryStream;
  raw: TBytes;
  err: string;
  pcm32: TFLACInt32Array;
  i, count, bits: Integer;
  opts: TFLACEncodeOptions;
  scale: Double;
  v: Double;
begin
  Result := False;
  FLastError := '';
  bits := FSettings.FLACBitsPerSample;
  if (bits <> 8) and (bits <> 16) and (bits <> 24) then
    begin
      FLastError := 'FLAC bits per sample must be 8, 16 or 24';
      Exit;
    end;
  count := AFrames * FSettings.Channels;
  if (AFrames <= 0) or (APcm = nil) then
    begin
      FLastError := 'FLAC encoder requires PCM samples';
      Exit;
    end;
  scale := (Int64(1) shl (bits - 1)) - 1;
  SetLength(pcm32, count);
  for i := 0 to count - 1 do
    begin
      v := PtrAt(APcm, i)^;
      if v > 1.0 then v := 1.0 else if v < -1.0 then v := -1.0;
      pcm32[i] := Int32(Round(v * scale));
    end;
  opts := FLACDefaultEncodeOptions;
  opts.CompressionLevel := FSettings.FLACCompressionLevel;
  opts.BlockSize := FSettings.FLACBlockSize;
  opts.WriteVorbisComment := False;
  opts.Vendor := 'Z.Container';
  ms := TCore_MemoryStream.Create;
  try
    if not FLACEncodePcmStream(pcm32, AFrames, FSettings.SampleRate,
      FSettings.Channels, bits, ms, opts, err) then
      begin
        FLastError := 'FLAC encode failed: ' + err;
        Exit;
      end;
    SetLength(raw, ms.Size);
    if Length(raw) > 0 then
      begin
        ms.Position := 0;
        ms.ReadBuffer(raw[0], Length(raw));
      end;
  finally
    ms.Free;
  end;
  Result := LoadRawEncoded(raw);
end;

procedure TFLACContainerAudioEncoder.DrainSinkFrames;
var
  frames: TBytesArray;
  i: Integer;
  remaining, dur: Int64;
begin
  if FSink = nil then Exit;
  FSink.DrainFrames(frames);
  for i := 0 to High(frames) do
    begin
      remaining := FSubmittedSamples - FEmittedSamples;
      if remaining <= 0 then
        dur := FBlockSize
      else if remaining > FBlockSize then
        dur := FBlockSize
      else
        dur := remaining;
      AppendStreamFrame(frames[i], Integer(dur));
      Inc(FEmittedSamples, dur);
    end;
end;

function TFLACContainerAudioEncoder.StartStream: Boolean;
var
  bits, blockSize: Integer;
  hdr: TBytes;
begin
  Result := False;
  FLastError := '';
  if FEncoder <> nil then
    begin
      FLastError := 'FLAC stream is already started';
      Exit;
    end;
  bits := FSettings.FLACBitsPerSample;
  if (bits <> 8) and (bits <> 16) and (bits <> 24) then
    begin
      FLastError := 'FLAC bits per sample must be 8, 16 or 24';
      Exit;
    end;
  blockSize := FSettings.FLACBlockSize;
  if blockSize <= 0 then blockSize := 4096;
  FSink := TFLACCaptureStream.Create;
  FEncoder := TFLACEncoder.Create(FSink);
  if not FEncoder.WriteHeader(FSettings.SampleRate, FSettings.Channels, bits,
    blockSize, FSettings.FLACCompressionLevel, False, 'Z.Container') then
    begin
      FLastError := 'FLAC open failed: ' + FEncoder.LastError;
      Exit;
    end;
  FSink.CaptureEnabled(True);
  FBlockSize := blockSize;
  FSubmittedSamples := 0;
  FEmittedSamples := 0;
  hdr := FSink.HeaderBytes;
  BeginStreamInfo(ckFLAC, FSettings.SampleRate, FSettings.Channels,
    FSettings.BitrateKbps, bits, blockSize, hdr);
  Result := True;
end;

function TFLACContainerAudioEncoder.EncodePcmChunk(const APcm: PSingle;
  AFrames: Integer): Boolean;
var
  pcm32: TFLACInt32Array;
  i, count: Integer;
  bits: Integer;
  scale: Double;
  v: Double;
begin
  Result := False;
  FLastError := '';
  if FEncoder = nil then
    begin
      if not StartStream then
        Exit;
    end;
  if (AFrames <= 0) or (APcm = nil) then
    begin
      FLastError := 'FLAC encoder requires PCM samples';
      Exit;
    end;
  bits := FSettings.FLACBitsPerSample;
  count := AFrames * FSettings.Channels;
  scale := (Int64(1) shl (bits - 1)) - 1;
  SetLength(pcm32, count);
  for i := 0 to count - 1 do
    begin
      v := PtrAt(APcm, i)^;
      if v > 1.0 then v := 1.0 else if v < -1.0 then v := -1.0;
      pcm32[i] := Int32(Round(v * scale));
    end;
  if not FEncoder.WriteSamples(@pcm32[0], AFrames) then
    begin
      FLastError := 'FLAC encode failed: ' + FEncoder.LastError;
      Exit;
    end;
  Inc(FSubmittedSamples, AFrames);
  DrainSinkFrames;
  Result := True;
end;

function TFLACContainerAudioEncoder.FinishStream: Boolean;
var
  hdr: TBytes;
begin
  Result := False;
  FLastError := '';
  if FStreamEnded then
    begin
      Result := True;
      Exit;
    end;
  if FEncoder = nil then
    begin
      FLastError := 'FLAC stream was not started';
      Exit;
    end;
  if not FEncoder.Finish then
    begin
      FLastError := 'FLAC finish failed: ' + FEncoder.LastError;
      Exit;
    end;
  DrainSinkFrames;
  FStreamEnded := True;
  hdr := FSink.HeaderBytes;
  FCodecPrivate := hdr;
  FInfo.CodecPrivate := FCodecPrivate;
  if FStreamTotalFrames <= 0 then
    begin
      FLastError := 'FLAC encoder produced no frames';
      Exit;
    end;
  Result := True;
end;

{ TOpusContainerAudioEncoder }

destructor TOpusContainerAudioEncoder.Destroy;
begin
  FEncoder.Free;
  inherited Destroy;
end;

function TOpusContainerAudioEncoder.EncodePcm(const APcm: PSingle;
  AFrames: Integer): Boolean;
var
  enc: TOpusEncoder;
  frameSamples, pos, n, i, ret, totalBytes: Integer;
  pcmBuf: TPcmArray;
  packet: TByteArray;
begin
  Result := False;
  FLastError := '';
  if FSettings.SampleRate <> 48000 then
    begin
      FLastError := 'Opus encoder requires 48000 Hz PCM';
      Exit;
    end;
  if (FSettings.Channels < 1) or (FSettings.Channels > 2) then
    begin
      FLastError := 'Opus encoder supports 1 or 2 channels';
      Exit;
    end;
  if (AFrames <= 0) or (APcm = nil) then
    begin
      FLastError := 'Opus encoder requires PCM samples';
      Exit;
    end;
  frameSamples := FSettings.OpusFrameSamples;
  if (frameSamples <> 120) and (frameSamples <> 240) and
    (frameSamples <> 480) and (frameSamples <> 960) then
    frameSamples := 960;
  enc := TOpusEncoder.Create(48000, FSettings.Channels,
    FSettings.BitrateKbps * 1000, FSettings.OpusBandwidth);
  try
    enc.FrameSamples := frameSamples;
    SetLength(FFrames, 0);
    SetLength(FDurations, 0);
    pos := 0;
    totalBytes := 0;
    while pos < AFrames do
      begin
        n := AFrames - pos;
        if n > frameSamples then n := frameSamples;
        SetLength(pcmBuf, frameSamples * FSettings.Channels);
        if n > 0 then
          CopyPtr(PtrAt(APcm, Int64(pos) * FSettings.Channels), @pcmBuf[0],
            n * FSettings.Channels * SizeOf(Single));
        if n < frameSamples then
          for i := n * FSettings.Channels to frameSamples * FSettings.Channels - 1 do
            pcmBuf[i] := 0;
        ret := enc.Encode(pcmBuf, packet);
        if ret <= 0 then
          begin
            FLastError := Format('Opus encode failed (%d)', [ret]);
            Exit;
          end;
        i := Length(FFrames);
        SetLength(FFrames, i + 1);
        SetLength(FDurations, i + 1);
        SetLength(FFrames[i], ret);
        CopyPtr(@packet[0], @FFrames[i][0], ret);
        FDurations[i] := frameSamples;
        Inc(totalBytes, ret);
        Inc(pos, frameSamples);
      end;
  finally
    enc.Free;
  end;
  FCodecPrivate := OpusBuildOpusHead(FSettings.Channels, 48000, 0);
  FillChar(FInfo, SizeOf(FInfo), 0);
  FInfo.Valid := True;
  FInfo.Codec := ckOpus;
  FInfo.SampleRate := 48000;
  FInfo.Channels := FSettings.Channels;
  FInfo.BitrateKbps := FSettings.BitrateKbps;
  FInfo.FrameCount := Length(FFrames);
  FInfo.FrameSamples := frameSamples;
  FInfo.BitsPerSample := 16;
  FInfo.CodecPrivate := FCodecPrivate;
  FStreamTotalFrames := Length(FFrames);
  Result := True;
end;

function TOpusContainerAudioEncoder.StartStream: Boolean;
var
  frameSamples: Integer;
  head: TBytes;
begin
  Result := False;
  FLastError := '';
  if FEncoder <> nil then
    begin
      FLastError := 'Opus stream is already started';
      Exit;
    end;
  if FSettings.SampleRate <> 48000 then
    begin
      FLastError := 'Opus encoder requires 48000 Hz PCM';
      Exit;
    end;
  if (FSettings.Channels < 1) or (FSettings.Channels > 2) then
    begin
      FLastError := 'Opus encoder supports 1 or 2 channels';
      Exit;
    end;
  frameSamples := FSettings.OpusFrameSamples;
  if (frameSamples <> 120) and (frameSamples <> 240) and
    (frameSamples <> 480) and (frameSamples <> 960) then
    frameSamples := 960;
  FEncoder := TOpusEncoder.Create(48000, FSettings.Channels,
    FSettings.BitrateKbps * 1000, FSettings.OpusBandwidth);
  FEncoder.FrameSamples := frameSamples;
  FFrameSamples := frameSamples;
  FPendingFrames := 0;
  SetLength(FPendingPcm, 0);
  head := OpusBuildOpusHead(FSettings.Channels, 48000, 0);
  BeginStreamInfo(ckOpus, 48000, FSettings.Channels, FSettings.BitrateKbps,
    16, frameSamples, head);
  Result := True;
end;

function TOpusContainerAudioEncoder.EmitOpusFrame(APcm: PSingle;
  ACount: Integer): Boolean;
var
  pcmBuf: TPcmArray;
  packet: TByteArray;
  i, ret: Integer;
  data: TBytes;
begin
  Result := False;
  SetLength(pcmBuf, FFrameSamples * FSettings.Channels);
  if ACount > FFrameSamples then ACount := FFrameSamples;
  if (ACount > 0) and (APcm <> nil) then
    CopyPtr(APcm, @pcmBuf[0], ACount * FSettings.Channels * SizeOf(Single));
  for i := ACount * FSettings.Channels to
    FFrameSamples * FSettings.Channels - 1 do
    pcmBuf[i] := 0;
  ret := FEncoder.Encode(pcmBuf, packet);
  if ret <= 0 then
    begin
      FLastError := Format('Opus encode failed (%d)', [ret]);
      Exit;
    end;
  SetLength(data, ret);
  CopyPtr(@packet[0], @data[0], ret);
  AppendStreamFrame(data, FFrameSamples);
  Result := True;
end;

function TOpusContainerAudioEncoder.EncodePcmChunk(const APcm: PSingle;
  AFrames: Integer): Boolean;
var
  oldCount, totalCount, pos, rem, ch: Integer;
begin
  Result := False;
  FLastError := '';
  if FEncoder = nil then
    begin
      if not StartStream then
        Exit;
    end;
  if (AFrames <= 0) or (APcm = nil) then
    begin
      FLastError := 'Opus encoder requires PCM samples';
      Exit;
    end;
  ch := FSettings.Channels;
  oldCount := FPendingFrames;
  totalCount := oldCount + AFrames;
  SetLength(FPendingPcm, totalCount * ch);
  CopyPtr(PtrAt(APcm, 0), @FPendingPcm[oldCount * ch],
    AFrames * ch * SizeOf(Single));
  FPendingFrames := totalCount;
  pos := 0;
  while pos + FFrameSamples <= FPendingFrames do
    begin
      if not EmitOpusFrame(@FPendingPcm[pos * ch], FFrameSamples) then
        Exit;
      Inc(pos, FFrameSamples);
    end;
  rem := FPendingFrames - pos;
  if rem > 0 then
    CopyPtr(@FPendingPcm[pos * ch], @FPendingPcm[0], rem * ch * SizeOf(Single));
  FPendingFrames := rem;
  Result := True;
end;

function TOpusContainerAudioEncoder.FinishStream: Boolean;
begin
  Result := False;
  FLastError := '';
  if FStreamEnded then
    begin
      Result := True;
      Exit;
    end;
  if FEncoder = nil then
    begin
      FLastError := 'Opus stream was not started';
      Exit;
    end;
  if FPendingFrames > 0 then
    begin
      if not EmitOpusFrame(@FPendingPcm[0], FPendingFrames) then
        Exit;
      FPendingFrames := 0;
      SetLength(FPendingPcm, 0);
    end;
  if FStreamTotalFrames <= 0 then
    begin
      FLastError := 'Opus encoder produced no frames';
      Exit;
    end;
  FStreamEnded := True;
  Result := True;
end;

{ Worker jobs and outputs }

type
  TContainerVideoJob = class
  public
    Raster: TMRaster;
    Tag: Int64;
  end;

  TContainerVideoOutputObj = class
  public
    Sample: TBytes;
    IsKey: Boolean;
    Tag: Int64;
  end;

  TContainerAudioJob = class
  public
    Pcm: TArray<Single>;
    Frames: Integer;
    Tag: Int64;
  end;

  TContainerAudioOutputObj = class
  public
    Frame: TBytes;
    Duration: Integer;
    Tag: Int64;
  end;

{ TContainerEncodeWorkerBase }

constructor TContainerEncodeWorkerBase.Create;
begin
  inherited Create(True);
  FLock := TCriticalSection.Create;
  FDataEvent := TSimpleEvent.Create;
  FResumeEvent := TSimpleEvent.Create;
  FPauseEvent := TSimpleEvent.Create;
  FDrainedEvent := TSimpleEvent.Create;
  FOutputEvent := TSimpleEvent.Create;
  FReadyEvent := TSimpleEvent.Create;
  FJobs := TList.Create;
  FPaused := False;
  FClosing := False;
  FWorking := False;
  FInitialized := False;
  FFatal := False;
  FThreadDone := False;
  FStarted := False;
  FLastError := '';
end;

destructor TContainerEncodeWorkerBase.Destroy;
begin
  if FStarted then
    Close;
  FJobs.Free;
  FDataEvent.Free;
  FResumeEvent.Free;
  FPauseEvent.Free;
  FDrainedEvent.Free;
  FOutputEvent.Free;
  FReadyEvent.Free;
  FLock.Free;
  inherited Destroy;
end;

procedure TContainerEncodeWorkerBase.SetError(const AMessage: string);
begin
  FLock.Acquire;
  try
    FLastError := AMessage;
  finally
    FLock.Release;
  end;
end;

procedure TContainerEncodeWorkerBase.Fail(const AMessage: string);
begin
  FLock.Acquire;
  try
    if FLastError = '' then
      FLastError := AMessage;
    FFatal := True;
  finally
    FLock.Release;
  end;
end;

procedure TContainerEncodeWorkerBase.StartWorker;
begin
  FStarted := True;
  Start;
  FReadyEvent.WaitFor(CONTAINER_WORKER_WAIT_INFINITE);
end;

function TContainerEncodeWorkerBase.Opened: Boolean;
begin
  FLock.Acquire;
  try
    Result := FInitialized;
  finally
    FLock.Release;
  end;
end;

function TContainerEncodeWorkerBase.LastError: string;
begin
  FLock.Acquire;
  try
    Result := FLastError;
  finally
    FLock.Release;
  end;
end;

function TContainerEncodeWorkerBase.Exited: Boolean;
begin
  FLock.Acquire;
  try
    Result := FThreadDone;
  finally
    FLock.Release;
  end;
end;

function TContainerEncodeWorkerBase.PendingJobs: Integer;
begin
  FLock.Acquire;
  try
    Result := FJobs.Count;
  finally
    FLock.Release;
  end;
end;

procedure TContainerEncodeWorkerBase.Pause;
begin
  FLock.Acquire;
  try
    if FThreadDone or FClosing or (not FInitialized) or FFatal then
      Exit;
    if not FPaused then
      begin
        FPaused := True;
        FPauseEvent.ResetEvent;
        FResumeEvent.ResetEvent;
        FDataEvent.SetEvent;
      end;
  finally
    FLock.Release;
  end;
  while not Exited do
    begin
      if FPauseEvent.WaitFor(50) = wrSignaled then
        Break;
    end;
end;

procedure TContainerEncodeWorkerBase.Resume;
begin
  FLock.Acquire;
  try
    if FPaused and (not FClosing) then
      begin
        FPaused := False;
        FResumeEvent.SetEvent;
        FDataEvent.SetEvent;
      end;
  finally
    FLock.Release;
  end;
end;

function TContainerEncodeWorkerBase.WaitIdle(ATimeoutMs: Cardinal): Boolean;
var
  waitRes: TWaitResult;
begin
  FLock.Acquire;
  try
    if (FJobs.Count = 0) and (not FWorking) then
      begin
        Result := True;
        Exit;
      end;
  finally
    FLock.Release;
  end;
  waitRes := FDrainedEvent.WaitFor(ATimeoutMs);
  if waitRes <> wrSignaled then
    begin
      Result := False;
      Exit;
    end;
  FLock.Acquire;
  try
    Result := (FJobs.Count = 0) and (not FWorking);
  finally
    FLock.Release;
  end;
end;

procedure TContainerEncodeWorkerBase.Close;
begin
  if not FStarted then
    Exit;
  FLock.Acquire;
  try
    if not FClosing then
      begin
        FClosing := True;
        FPaused := False;
        FResumeEvent.SetEvent;
        FDataEvent.SetEvent;
      end;
  finally
    FLock.Release;
  end;
  WaitFor;
end;

procedure TContainerEncodeWorkerBase.FinalizeWorker;
begin
end;

procedure TContainerEncodeWorkerBase.CloseWorker;
begin
end;

procedure TContainerEncodeWorkerBase.Execute;
var
  job: TObject;
  i: Integer;
  ok: Boolean;
  stopNow: Boolean;
begin
  ok := False;
  try
    try
      ok := OpenWorker;
    except
      on E: Core_Exception do
        begin
          Fail('worker open failed: ' + E.Message);
          ok := False;
        end;
    end;
    FLock.Acquire;
    try
      FInitialized := ok;
    finally
      FLock.Release;
    end;
    FReadyEvent.SetEvent;
    if not ok then
      Exit;
    while True do
      begin
        job := nil;
        while True do
          begin
            FLock.Acquire;
            if FPaused and (not FClosing) then
              begin
                FWorking := False;
                if FJobs.Count = 0 then
                  FDrainedEvent.SetEvent;
                FPauseEvent.SetEvent;
                FLock.Release;
                FResumeEvent.WaitFor(CONTAINER_WORKER_WAIT_INFINITE);
                Continue;
              end;
            if FJobs.Count > 0 then
              begin
                job := TObject(FJobs[0]);
                FJobs.Delete(0);
                FWorking := True;
                FLock.Release;
                Break;
              end;
            if FClosing then
              begin
                FWorking := False;
                FDrainedEvent.SetEvent;
                FLock.Release;
                Break;
              end;
            FDataEvent.ResetEvent;
            FLock.Release;
            FDataEvent.WaitFor(CONTAINER_WORKER_WAIT_INFINITE);
          end;
        if job = nil then
          Break;
        try
          ProcessJob(job);
        except
          on E: Core_Exception do
            Fail('worker job failed: ' + E.Message);
        end;
        FreeJob(job);
        job := nil;
        FLock.Acquire;
        try
          FWorking := False;
          stopNow := FFatal;
          if FJobs.Count = 0 then
            FDrainedEvent.SetEvent;
        finally
          FLock.Release;
        end;
        if stopNow then
          Break;
      end;
  finally
    if FInitialized and FClosing and (not FFatal) then
      begin
        try
          FinalizeWorker;
        except
          on E: Core_Exception do
            Fail('worker finalize failed: ' + E.Message);
        end;
      end;
    FLock.Acquire;
    try
      for i := FJobs.Count - 1 downto 0 do
        FreeJob(TObject(FJobs[i]));
      FJobs.Clear;
      FWorking := False;
      FPaused := False;
      FThreadDone := True;
      FDrainedEvent.SetEvent;
      FPauseEvent.SetEvent;
    finally
      FLock.Release;
    end;
    try
      CloseWorker;
    except
      on E: Core_Exception do
        begin
        end;
    end;
    FOutputEvent.SetEvent;
    FDataEvent.SetEvent;
  end;
end;

{ TContainerVideoEncodeWorker }

constructor TContainerVideoEncodeWorker.Create(
  const ASettings: TContainerVideoEncodeSettings);
begin
  inherited Create;
  FSettings := ASettings;
  FEncoder := nil;
  FCodecPrivateReady := False;
  FCodecEvent := TSimpleEvent.Create;
  FOutputs := TList.Create;
  FSubmittedFrames := 0;
  FProcessedFrames := 0;
  FOnFrame := nil;
  StartWorker;
end;

destructor TContainerVideoEncodeWorker.Destroy;
var
  i: Integer;
begin
  if FStarted then
    Close;
  if FOutputs <> nil then
    begin
      for i := 0 to FOutputs.Count - 1 do
        TObject(FOutputs[i]).Free;
      FOutputs.Free;
      FOutputs := nil;
    end;
  FCodecEvent.Free;
  inherited Destroy;
end;

function TContainerVideoEncodeWorker.OpenWorker: Boolean;
begin
  Result := False;
  FEncoder := CreateContainerVideoEncoder(FSettings.Codec);
  if FEncoder = nil then
    begin
      Fail('unsupported video codec');
      Exit;
    end;
  if not FEncoder.Open(FSettings) then
    begin
      Fail('video open failed: ' + FEncoder.LastError);
      Exit;
    end;
  Result := True;
end;

procedure TContainerVideoEncodeWorker.CloseWorker;
begin
  if FEncoder <> nil then
    begin
      FEncoder.Free;
      FEncoder := nil;
    end;
end;

procedure TContainerVideoEncodeWorker.FreeJob(AJob: TObject);
var
  job: TContainerVideoJob;
begin
  if AJob = nil then Exit;
  if AJob is TContainerVideoJob then
    begin
      job := TContainerVideoJob(AJob);
      job.Raster.Free;
      job.Free;
    end
  else
    AJob.Free;
end;

procedure TContainerVideoEncodeWorker.ProcessJob(AJob: TObject);
var
  job: TContainerVideoJob;
  sample: TBytes;
  isKey: Boolean;
  outObj: TContainerVideoOutputObj;
begin
  job := TContainerVideoJob(AJob);
  if not FEncoder.EncodeFrame(job.Raster, sample, isKey) then
    begin
      Fail('video encode failed: ' + FEncoder.LastError);
      Exit;
    end;
  FLock.Acquire;
  try
    if (not FCodecPrivateReady) and (Length(FEncoder.CodecPrivate) > 0) then
      begin
        FCodecPrivate := FEncoder.CodecPrivate;
        FCodecPrivateReady := True;
        FCodecEvent.SetEvent;
      end;
    outObj := TContainerVideoOutputObj.Create;
    outObj.Sample := sample;
    outObj.IsKey := isKey;
    outObj.Tag := job.Tag;
    FOutputs.Add(outObj);
    Inc(FProcessedFrames);
  finally
    FLock.Release;
  end;
  FOutputEvent.SetEvent;
  if Assigned(FOnFrame) then
    FOnFrame(Self, sample, isKey, job.Tag);
end;

function TContainerVideoEncodeWorker.SubmitRaster(ARaster: TMRaster;
  ATag: Int64): Boolean;
var
  copy: TMRaster;
  job: TContainerVideoJob;
  accepted: Boolean;
begin
  Result := False;
  accepted := False;
  if ARaster = nil then
    Exit;
  copy := nil;
  try
    copy := ARaster.Clone;
  except
    copy := nil;
  end;
  if (copy = nil) or (copy.Width <= 0) or (copy.Height <= 0) then
    begin
      copy.Free;
      Exit;
    end;
  job := TContainerVideoJob.Create;
  job.Raster := copy;
  job.Tag := ATag;
  FLock.Acquire;
  try
    if not (FClosing or FFatal or (not FInitialized) or FThreadDone) then
      begin
        FJobs.Add(job);
        Inc(FSubmittedFrames);
        FDrainedEvent.ResetEvent;
        FDataEvent.SetEvent;
        accepted := True;
      end;
  finally
    FLock.Release;
  end;
  if not accepted then
    begin
      FreeJob(job);
      Exit;
    end;
  Result := True;
end;

function TContainerVideoEncodeWorker.TryGetFrame(out ASample: TBytes;
  out AIsKey: Boolean; out ATag: Int64): Boolean;
var
  outObj: TContainerVideoOutputObj;
begin
  Result := False;
  ASample := nil;
  AIsKey := False;
  ATag := 0;
  FLock.Acquire;
  try
    if FOutputs.Count > 0 then
      begin
        outObj := TContainerVideoOutputObj(FOutputs[0]);
        FOutputs.Delete(0);
        ASample := outObj.Sample;
        AIsKey := outObj.IsKey;
        ATag := outObj.Tag;
        outObj.Free;
        if FOutputs.Count = 0 then
          FOutputEvent.ResetEvent;
        Result := True;
      end;
  finally
    FLock.Release;
  end;
end;

function TContainerVideoEncodeWorker.WaitFrame(out ASample: TBytes;
  out AIsKey: Boolean; out ATag: Int64; ATimeoutMs: Cardinal): Boolean;
begin
  if TryGetFrame(ASample, AIsKey, ATag) then
    begin
      Result := True;
      Exit;
    end;
  if FOutputEvent.WaitFor(ATimeoutMs) = wrSignaled then
    Result := TryGetFrame(ASample, AIsKey, ATag)
  else
    Result := False;
end;

function TContainerVideoEncodeWorker.TryGetCodecPrivate(
  out AData: TBytes): Boolean;
begin
  AData := nil;
  FLock.Acquire;
  try
    if FCodecPrivateReady and (Length(FCodecPrivate) > 0) then
      begin
        AData := FCodecPrivate;
        Result := True;
      end
    else
      Result := False;
  finally
    FLock.Release;
  end;
end;

function TContainerVideoEncodeWorker.WaitCodecPrivate(out AData: TBytes;
  ATimeoutMs: Cardinal): Boolean;
begin
  if TryGetCodecPrivate(AData) then
    begin
      Result := True;
      Exit;
    end;
  if FCodecEvent.WaitFor(ATimeoutMs) = wrSignaled then
    Result := TryGetCodecPrivate(AData)
  else
    Result := False;
end;

{ TContainerAudioEncodeWorker }

constructor TContainerAudioEncodeWorker.Create(
  const ASettings: TContainerAudioEncodeSettings);
begin
  inherited Create;
  FSettings := ASettings;
  FEncoder := nil;
  FillChar(FStreamInfo, SizeOf(FStreamInfo), 0);
  FInfoReady := False;
  FOutputs := TList.Create;
  FSubmittedChunks := 0;
  FProducedFrames := 0;
  FOnFrame := nil;
  StartWorker;
end;

destructor TContainerAudioEncodeWorker.Destroy;
var
  i: Integer;
begin
  if FStarted then
    Close;
  if FOutputs <> nil then
    begin
      for i := 0 to FOutputs.Count - 1 do
        TObject(FOutputs[i]).Free;
      FOutputs.Free;
      FOutputs := nil;
    end;
  inherited Destroy;
end;

function TContainerAudioEncodeWorker.OpenWorker: Boolean;
begin
  Result := False;
  FEncoder := CreateContainerAudioEncoder(FSettings);
  if FEncoder = nil then
    begin
      Fail('unsupported audio codec');
      Exit;
    end;
  if not FEncoder.StartStream then
    begin
      Fail('audio open failed: ' + FEncoder.LastError);
      Exit;
    end;
  FLock.Acquire;
  try
    FStreamInfo := FEncoder.Info;
    FStreamInfo.CodecPrivate := FEncoder.CodecPrivate;
    FInfoReady := True;
  finally
    FLock.Release;
  end;
  Result := True;
end;

procedure TContainerAudioEncodeWorker.FinalizeWorker;
begin
  if FEncoder = nil then Exit;
  if not FEncoder.FinishStream then
    begin
      Fail('audio finish failed: ' + FEncoder.LastError);
      Exit;
    end;
  CollectNewFrames(0);
  FLock.Acquire;
  try
    FStreamInfo := FEncoder.Info;
    FStreamInfo.CodecPrivate := FEncoder.CodecPrivate;
  finally
    FLock.Release;
  end;
end;

procedure TContainerAudioEncodeWorker.CloseWorker;
begin
  if FEncoder <> nil then
    begin
      FEncoder.Free;
      FEncoder := nil;
    end;
end;

procedure TContainerAudioEncodeWorker.FreeJob(AJob: TObject);
begin
  if AJob <> nil then
    AJob.Free;
end;

procedure TContainerAudioEncodeWorker.CollectNewFrames(const ATag: Int64);
var
  count, i: Integer;
  localFrames: TBytesArray;
  localDurs: TArray<Integer>;
  outObj: TContainerAudioOutputObj;
begin
  if FEncoder = nil then Exit;
  count := FEncoder.FrameCount;
  if count <= 0 then Exit;
  SetLength(localFrames, count);
  SetLength(localDurs, count);
  for i := 0 to count - 1 do
    begin
      localFrames[i] := FEncoder.Frame(i);
      localDurs[i] := FEncoder.FrameDuration(i);
    end;
  FEncoder.ClearFrames;
  FLock.Acquire;
  try
    for i := 0 to count - 1 do
      begin
        outObj := TContainerAudioOutputObj.Create;
        outObj.Frame := localFrames[i];
        outObj.Duration := localDurs[i];
        outObj.Tag := ATag;
        FOutputs.Add(outObj);
      end;
    Inc(FProducedFrames, count);
  finally
    FLock.Release;
  end;
  FOutputEvent.SetEvent;
  if Assigned(FOnFrame) then
    for i := 0 to count - 1 do
      FOnFrame(Self, localFrames[i], localDurs[i], ATag);
end;

procedure TContainerAudioEncodeWorker.ProcessJob(AJob: TObject);
var
  job: TContainerAudioJob;
begin
  job := TContainerAudioJob(AJob);
  if not FEncoder.EncodePcmChunk(@job.Pcm[0], job.Frames) then
    begin
      Fail('audio encode failed: ' + FEncoder.LastError);
      Exit;
    end;
  CollectNewFrames(job.Tag);
end;

function TContainerAudioEncodeWorker.SubmitPcm(const APcm: PSingle;
  AFrames: Integer; ATag: Int64): Boolean;
var
  job: TContainerAudioJob;
  count: Integer;
  accepted: Boolean;
begin
  Result := False;
  accepted := False;
  if (APcm = nil) or (AFrames <= 0) or (FSettings.Channels <= 0) then
    Exit;
  job := TContainerAudioJob.Create;
  count := AFrames * FSettings.Channels;
  SetLength(job.Pcm, count);
  CopyPtr(PtrAt(APcm, 0), @job.Pcm[0], count * SizeOf(Single));
  job.Frames := AFrames;
  job.Tag := ATag;
  FLock.Acquire;
  try
    if not (FClosing or FFatal or (not FInitialized) or FThreadDone) then
      begin
        FJobs.Add(job);
        Inc(FSubmittedChunks);
        FDrainedEvent.ResetEvent;
        FDataEvent.SetEvent;
        accepted := True;
      end;
  finally
    FLock.Release;
  end;
  if not accepted then
    begin
      job.Free;
      Exit;
    end;
  Result := True;
end;

function TContainerAudioEncodeWorker.TryGetFrame(out AFrame: TBytes;
  out ADuration: Integer; out ATag: Int64): Boolean;
var
  outObj: TContainerAudioOutputObj;
begin
  Result := False;
  AFrame := nil;
  ADuration := 0;
  ATag := 0;
  FLock.Acquire;
  try
    if FOutputs.Count > 0 then
      begin
        outObj := TContainerAudioOutputObj(FOutputs[0]);
        FOutputs.Delete(0);
        AFrame := outObj.Frame;
        ADuration := outObj.Duration;
        ATag := outObj.Tag;
        outObj.Free;
        if FOutputs.Count = 0 then
          FOutputEvent.ResetEvent;
        Result := True;
      end;
  finally
    FLock.Release;
  end;
end;

function TContainerAudioEncodeWorker.WaitFrame(out AFrame: TBytes;
  out ADuration: Integer; out ATag: Int64;
  ATimeoutMs: Cardinal): Boolean;
begin
  if TryGetFrame(AFrame, ADuration, ATag) then
    begin
      Result := True;
      Exit;
    end;
  if FOutputEvent.WaitFor(ATimeoutMs) = wrSignaled then
    Result := TryGetFrame(AFrame, ADuration, ATag)
  else
    Result := False;
end;

function TContainerAudioEncodeWorker.TryGetStreamInfo(
  out AInfo: TContainerAudioStreamInfo): Boolean;
begin
  FillChar(AInfo, SizeOf(AInfo), 0);
  FLock.Acquire;
  try
    Result := FInfoReady;
    if FInfoReady then
      AInfo := FStreamInfo;
  finally
    FLock.Release;
  end;
end;

{ TContainerEncoder }

constructor TContainerEncoder.Create(AFormat: TContainerFormat;
  const AOutputFile: string);
begin
  inherited Create;
  FWriter := TContainerWriter.Create(AFormat, AOutputFile);
  FVideoWorker := nil;
  FAudioWorker := nil;
  FVideoTrackSet := False;
  FAudioTrackSet := False;
  FVideoFramesWritten := 0;
  FVideoSubmitted := 0;
  FAudioFramesWritten := 0;
  FAudioPts := 0;
  FAudioSampleRate := 0;
  FHasPendingVideo := False;
  FHasPendingAudio := False;
  FFinished := False;
  FLastError := '';
end;

destructor TContainerEncoder.Destroy;
begin
  if FAudioWorker <> nil then
    begin
      FAudioWorker.Close;
      FAudioWorker.Free;
      FAudioWorker := nil;
    end;
  if FVideoWorker <> nil then
    begin
      FVideoWorker.Close;
      FVideoWorker.Free;
      FVideoWorker := nil;
    end;
  FWriter.Free;
  inherited Destroy;
end;

function TContainerEncoder.GetVideoEncoder: TContainerVideoEncoder;
begin
  if FVideoWorker <> nil then
    Result := FVideoWorker.Encoder
  else
    Result := nil;
end;

function TContainerEncoder.GetAudioEncoder: TContainerAudioEncoder;
begin
  if FAudioWorker <> nil then
    Result := FAudioWorker.Encoder
  else
    Result := nil;
end;

function TContainerEncoder.CheckWorkers: Boolean;
var
  e: string;
begin
  Result := False;
  if FAudioWorker <> nil then
    begin
      e := FAudioWorker.LastError;
      if e <> '' then
        begin
          FLastError := 'audio worker: ' + e;
          Exit;
        end;
    end;
  if FVideoWorker <> nil then
    begin
      e := FVideoWorker.LastError;
      if e <> '' then
        begin
          FLastError := 'video worker: ' + e;
          Exit;
        end;
    end;
  Result := True;
end;

function TContainerEncoder.OpenAudio(
  const ASettings: TContainerAudioEncodeSettings): Boolean;
var
  info: TContainerAudioStreamInfo;
begin
  Result := False;
  FLastError := '';
  if FAudioWorker <> nil then
    begin
      FLastError := 'audio track is already open';
      Exit;
    end;
  if FVideoSubmitted > 0 then
    begin
      FLastError := 'OpenAudio must be called before the first video frame';
      Exit;
    end;
  FAudioWorker := TContainerAudioEncodeWorker.Create(ASettings);
  if not FAudioWorker.Opened then
    begin
      FLastError := FAudioWorker.LastError;
      if FLastError = '' then FLastError := 'audio worker failed to open';
      FAudioWorker.Free;
      FAudioWorker := nil;
      Exit;
    end;
  if not FAudioWorker.TryGetStreamInfo(info) then
    begin
      FLastError := 'audio worker has no stream info';
      FAudioWorker.Close;
      FAudioWorker.Free;
      FAudioWorker := nil;
      Exit;
    end;
  if not FWriter.SetAudioTrack(FindAudioCodec(ASettings.Codec),
    info.SampleRate, info.Channels, info.BitrateKbps,
    info.CodecPrivate) then
    begin
      FLastError := 'SetAudioTrack failed: ' + FWriter.LastError;
      FAudioWorker.Close;
      FAudioWorker.Free;
      FAudioWorker := nil;
      Exit;
    end;
  FAudioSettings := ASettings;
  FAudioTrackSet := True;
  FAudioSampleRate := info.SampleRate;
  FAudioPts := 0;
  Result := True;
end;

function TContainerEncoder.LoadAudio(
  const ASettings: TContainerAudioEncodeSettings;
  const APcm: PSingle; AFrames: Integer): Boolean;
begin
  Result := False;
  FLastError := '';
  if FAudioWorker <> nil then
    begin
      FLastError := 'audio track is already loaded';
      Exit;
    end;
  if FVideoSubmitted > 0 then
    begin
      FLastError := 'LoadAudio must be called before the first video frame';
      Exit;
    end;
  if not OpenAudio(ASettings) then
    Exit;
  if not AddAudioPcm(APcm, AFrames) then
    begin
      CloseAudio;
      Exit;
    end;
  if not CloseAudio then
    Exit;
  Result := True;
end;

function TContainerEncoder.AddAudioPcm(const APcm: PSingle;
  AFrames: Integer; ATag: Int64): Boolean;
begin
  Result := False;
  FLastError := '';
  if FAudioWorker = nil then
    begin
      FLastError := 'audio track is not open';
      Exit;
    end;
  if not FAudioWorker.SubmitPcm(APcm, AFrames, ATag) then
    begin
      if FAudioWorker.LastError <> '' then
        FLastError := FAudioWorker.LastError
      else
        FLastError := 'audio PCM submit failed';
      Exit;
    end;
  Result := True;
end;

function TContainerEncoder.CloseAudio: Boolean;
begin
  Result := False;
  FLastError := '';
  if FAudioWorker = nil then
    begin
      Result := True;
      Exit;
    end;
  FAudioWorker.Close;
  if FAudioWorker.LastError <> '' then
    begin
      FLastError := 'audio worker: ' + FAudioWorker.LastError;
      Exit;
    end;
  Result := True;
end;

procedure TContainerEncoder.PauseAudio;
begin
  if FAudioWorker <> nil then
    FAudioWorker.Pause;
end;

procedure TContainerEncoder.ResumeAudio;
begin
  if FAudioWorker <> nil then
    FAudioWorker.Resume;
end;

function TContainerEncoder.OpenVideo(
  const ASettings: TContainerVideoEncodeSettings): Boolean;
begin
  Result := False;
  FLastError := '';
  if FVideoWorker <> nil then
    begin
      FLastError := 'video encoder is already open';
      Exit;
    end;
  FVideoWorker := TContainerVideoEncodeWorker.Create(ASettings);
  if not FVideoWorker.Opened then
    begin
      FLastError := FVideoWorker.LastError;
      if FLastError = '' then FLastError := 'video worker failed to open';
      FVideoWorker.Free;
      FVideoWorker := nil;
      Exit;
    end;
  FVideoSettings := ASettings;
  FVideoTrackSet := False;
  FVideoFramesWritten := 0;
  FVideoSubmitted := 0;
  FHasPendingVideo := False;
  FPendingVideo.Sample := nil;
  Result := True;
end;

function TContainerEncoder.AddVideoFrame(ARaster: TMRaster): Boolean;
begin
  Result := False;
  FLastError := '';
  if FVideoWorker = nil then
    begin
      FLastError := 'video encoder is not open';
      Exit;
    end;
  if not FVideoWorker.SubmitRaster(ARaster) then
    begin
      if FVideoWorker.LastError <> '' then
        FLastError := FVideoWorker.LastError
      else
        FLastError := 'video raster submit failed';
      Exit;
    end;
  Inc(FVideoSubmitted);
  Result := True;
end;

function TContainerEncoder.CloseVideo: Boolean;
begin
  Result := False;
  FLastError := '';
  if FVideoWorker = nil then
    begin
      Result := True;
      Exit;
    end;
  FVideoWorker.Close;
  if FVideoWorker.LastError <> '' then
    begin
      FLastError := 'video worker: ' + FVideoWorker.LastError;
      Exit;
    end;
  Result := True;
end;

function TContainerEncoder.CloseThreads: Boolean;
begin
  Result := False;
  FLastError := '';
  if FAudioWorker <> nil then
    if not CloseAudio then
      Exit;
  if FVideoWorker <> nil then
    if not CloseVideo then
      Exit;
  Result := True;
end;

procedure TContainerEncoder.PauseVideo;
begin
  if FVideoWorker <> nil then
    FVideoWorker.Pause;
end;

procedure TContainerEncoder.ResumeVideo;
begin
  if FVideoWorker <> nil then
    FVideoWorker.Resume;
end;

procedure TContainerEncoder.Pause;
begin
  PauseAudio;
  PauseVideo;
end;

procedure TContainerEncoder.Resume;
begin
  ResumeAudio;
  ResumeVideo;
end;

function TContainerEncoder.PeekVideo: Boolean;
begin
  if FHasPendingVideo then
    begin
      Result := True;
      Exit;
    end;
  if FVideoWorker = nil then
    begin
      Result := False;
      Exit;
    end;
  FHasPendingVideo := FVideoWorker.TryGetFrame(FPendingVideo.Sample,
    FPendingVideo.IsKey, FPendingVideo.Tag);
  Result := FHasPendingVideo;
end;

function TContainerEncoder.PeekAudio: Boolean;
begin
  if FHasPendingAudio then
    begin
      Result := True;
      Exit;
    end;
  if FAudioWorker = nil then
    begin
      Result := False;
      Exit;
    end;
  FHasPendingAudio := FAudioWorker.TryGetFrame(FPendingAudio.Frame,
    FPendingAudio.Duration, FPendingAudio.Tag);
  Result := FHasPendingAudio;
end;

function TContainerEncoder.WritePendingAudio: Boolean;
begin
  Result := False;
  if not FHasPendingAudio then
    begin
      Result := True;
      Exit;
    end;
  if FAudioSampleRate <= 0 then
    begin
      FLastError := 'invalid audio sample rate';
      Exit;
    end;
  if not FWriter.AddAudioSample(RawBytesPtr(FPendingAudio.Frame),
    Length(FPendingAudio.Frame), FAudioPts,
    FPendingAudio.Duration) then
    begin
      FLastError := 'AddAudioSample failed: ' + FWriter.LastError;
      Exit;
    end;
  Inc(FAudioPts, FPendingAudio.Duration);
  Inc(FAudioFramesWritten);
  FHasPendingAudio := False;
  FPendingAudio.Frame := nil;
  Result := True;
end;

function TContainerEncoder.DrainAllAvailableAudio: Boolean;
begin
  Result := False;
  while PeekAudio do
    if not WritePendingAudio then
      Exit;
  Result := True;
end;

function TContainerEncoder.DrainOutputs(ADrainAll: Boolean): Boolean;
var
  cp: TBytes;
  videoTime, audioTime: Double;
begin
  Result := False;
  if not CheckWorkers then
    Exit;
  if (FAudioWorker <> nil) and (not FAudioTrackSet) then
    begin
      Result := True;
      Exit;
    end;
  if (FVideoWorker <> nil) and (not FVideoTrackSet) then
    begin
      if not FVideoWorker.TryGetCodecPrivate(cp) then
        begin
          Result := True;
          Exit;
        end;
      if not FWriter.SetVideoTrack(FVideoSettings.Codec,
        FVideoSettings.Width, FVideoSettings.Height,
        FVideoSettings.FPSNum, FVideoSettings.FPSDen, cp) then
        begin
          FLastError := 'SetVideoTrack failed: ' + FWriter.LastError;
          Exit;
        end;
      FVideoTrackSet := True;
    end;
  if FVideoWorker = nil then
    begin
      if not DrainAllAvailableAudio then
        Exit;
      Result := True;
      Exit;
    end;
  while True do
    begin
      if not PeekVideo then
        begin
          if ADrainAll then
            if not DrainAllAvailableAudio then
              Exit;
          Break;
        end;
      videoTime := FVideoFramesWritten * FVideoSettings.FPSDen /
        FVideoSettings.FPSNum;
      if FAudioWorker <> nil then
        begin
          while True do
            begin
              if not PeekAudio then
                begin
                  if not ADrainAll then
                    begin
                      if not FAudioWorker.Exited then
                        begin
                          Result := True;
                          Exit;
                        end;
                    end;
                  Break;
                end;
              audioTime := FAudioPts / FAudioSampleRate;
              if audioTime > videoTime + 1e-9 then
                Break;
              if not WritePendingAudio then
                Exit;
            end;
        end;
      if not FWriter.AddVideoSample(RawBytesPtr(FPendingVideo.Sample),
        Length(FPendingVideo.Sample),
        FVideoFramesWritten * FVideoSettings.FPSDen, FVideoSettings.FPSDen,
        FPendingVideo.IsKey) then
        begin
          FLastError := 'AddVideoSample failed: ' + FWriter.LastError;
          Exit;
        end;
      Inc(FVideoFramesWritten);
      FHasPendingVideo := False;
      FPendingVideo.Sample := nil;
    end;
  Result := True;
end;

function TContainerEncoder.Pump: Boolean;
begin
  FLastError := '';
  Result := DrainOutputs(False);
end;

function TContainerEncoder.Finish: Boolean;
var
  finalAudio: TContainerAudioStreamInfo;
begin
  Result := False;
  FLastError := '';
  if FFinished then
    begin
      Result := True;
      Exit;
    end;
  if (FVideoWorker = nil) and (FAudioWorker = nil) then
    begin
      FLastError := 'no audio or video track was configured';
      Exit;
    end;
  if FAudioWorker <> nil then
    if not CloseAudio then
      Exit;
  if FVideoWorker <> nil then
    if not CloseVideo then
      Exit;
  if not CheckWorkers then
    Exit;
  if not DrainOutputs(True) then
    Exit;
  if (FVideoWorker <> nil) and (not FVideoTrackSet) then
    begin
      FLastError := 'video track has no encoded frames';
      Exit;
    end;
  if (FAudioWorker <> nil) and (not FAudioTrackSet) then
    begin
      FLastError := 'audio track is not configured';
      Exit;
    end;
  if (FAudioWorker <> nil) and FAudioTrackSet then
    begin
      FillChar(finalAudio, SizeOf(finalAudio), 0);
      if FAudioWorker.TryGetStreamInfo(finalAudio) and
        (Length(finalAudio.CodecPrivate) > 0) then
        if not FWriter.UpdateAudioCodecPrivate(finalAudio.CodecPrivate) then
          begin
            FLastError := 'audio codec private update failed: ' +
              FWriter.LastError;
            Exit;
          end;
    end;
  if not FWriter.Finish then
    begin
      FLastError := 'container finish failed: ' + FWriter.LastError;
      Exit;
    end;
  FFinished := True;
  Result := True;
end;

function CreateContainerVideoEncoder(ACodec: TCodecKind): TContainerVideoEncoder;
begin
  case ACodec of
    ckH264: Result := TH264ContainerVideoEncoder.Create;
    ckH265: Result := TH265ContainerVideoEncoder.Create;
  else
    Result := nil;
  end;
end;

function CreateContainerAudioEncoder(const ASettings: TContainerAudioEncodeSettings):
  TContainerAudioEncoder;
begin
  case ASettings.Codec of
    ckMP3: Result := TMP3ContainerAudioEncoder.Create(ASettings);
    ckAAC: Result := TAACContainerAudioEncoder.Create(ASettings);
    ckFLAC: Result := TFLACContainerAudioEncoder.Create(ASettings);
    ckOpus: Result := TOpusContainerAudioEncoder.Create(ASettings);
  else
    Result := nil;
  end;
end;

end.
