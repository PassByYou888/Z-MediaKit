unit MediaKit.Container.Base;

{ Abstract base classes shared by all Z.Container muxers and demuxers.

  TContainerWriterBase owns the common writer state (stream, two track slots,
  codec class references, timing validation and NextPTS/EndPTS bookkeeping) and
  delegates the format-specific work to DoBeginFile / DoAddSample / DoFinish.
  TContainerReaderBase defines the common read/demux contract so the unified
  facade and callers can hold a polymorphic reader/writer reference.

  Container formats (MP4, MKV, and any future format) only implement their own
  file syntax; codec-specific rules live in Z.Container.Codec class hierarchy. }

{$DEFINE FPC_DELPHI_MODE}
{$I ..\dep\Z.Define.inc}

interface

uses
  SysUtils, Classes, Math, Z.Core,
  MediaKit.Container.Types, MediaKit.Container.Codec;

type
  { One encoded sample as recorded by a writer. Offsets/PTS/Duration use the
    owning track's Timescale units. }
  TContainerWriteSample = record
    Offset: Int64;
    Size: Int64;
    PTS: Int64;
    Duration: Int64;
    IsKey: Boolean;
  end;
  TContainerWriteSampleArray = array of TContainerWriteSample;

  { State for one of the two fixed track slots (0 = video, 1 = audio). }
  TContainerWriteTrack = record
    Present: Boolean;
    Kind: TTrackKind;
    Codec: TCodecKind;
    CodecClass: TContainerCodecClass;
    TrackID: Integer;
    Width: Integer;
    Height: Integer;
    FPSNum: Integer;
    FPSDen: Integer;
    SampleRate: Integer;
    Channels: Integer;
    BitrateKbps: Integer;
    Bitrate: Int64;
    Timescale: Int64;
    DefaultDuration: Int64;
    CodecPrivate: TBytes;
    NextPTS: Int64;
    EndPTS: Int64;
  end;

  TContainerWriterBase = class abstract
  protected
    FStream: TCore_Stream;
    FOwnsStream: Boolean;
    FLastError: string;
    FTracks: array[0..1] of TContainerWriteTrack;
    FBegun: Boolean;
    FFinished: Boolean;
    procedure ResetTracks;
    procedure AssignTrackIDs;
    function EnsureBegun: Boolean;
    function DoBeginFile: Boolean; virtual; abstract;
    function DoAddSample(ATrack: Integer; AData: PByte; ASize: Int64;
      APTS, ADuration: Int64; AKey: Boolean): Boolean; virtual; abstract;
    function DoFinish: Boolean; virtual; abstract;
    function AddSample(ATrack: Integer; AData: PByte; ASize: Int64;
      APTS, ADuration: Int64; AKey: Boolean): Boolean;
  public
    constructor Create(const AFileName: string); overload;
    constructor Create(AStream: TCore_Stream; AOwnStream: Boolean = False); overload;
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
    { Updates the audio track's codec private before Finish. Streaming
      encoders use this to hand over final codec headers (for example a FLAC
      STREAMINFO with the completed sample count and MD5) after all frames
      have been produced. }
    function UpdateAudioCodecPrivate(const ACodecPrivate: TBytes): Boolean;
    function Finish: Boolean;
    property LastError: string read FLastError;
    property VideoTimescale: Int64 read FTracks[0].Timescale;
    property AudioTimescale: Int64 read FTracks[1].Timescale;
  end;

  TContainerReaderBase = class abstract
  protected
    FOpened: Boolean;
    FLastError: string;
  public
    constructor Create;
    function OpenFile(const AFileName: string): Boolean; virtual; abstract;
    { Opens a container from an already positioned TCore_Stream. When
      AOwnStream is True the reader frees the stream in Close/Destroy.
      Format readers keep the stream (or a decoded in-memory copy) for
      subsequent ReadSample calls. }
    function OpenStream(AStream: TCore_Stream;
      AOwnStream: Boolean = False): Boolean; virtual; abstract;
    procedure Close; virtual; abstract;
    function GetTrackCount: Integer; virtual; abstract;
    function TrackInfo(AIndex: Integer): TContainerTrackInfo; virtual; abstract;
    function SampleCount(ATrackIndex: Integer): Int64; virtual; abstract;
    function SampleInfo(ATrackIndex: Integer;
      ASampleIndex: Int64): TContainerSample; virtual; abstract;
    { Returns a non-owning view into the reader's memory. The pointer stays
      valid until the next ReadSample call or Close on this reader. }
    function ReadSample(ATrackIndex: Integer; ASampleIndex: Int64;
      out AData: PByte; out ASize: Int64): Boolean; virtual; abstract;
    property Opened: Boolean read FOpened;
    property LastError: string read FLastError;
    property TrackCount: Integer read GetTrackCount;
  end;

implementation

{ -------------------------------------------------------------------------- }
{ TContainerWriterBase                                                        }
{ -------------------------------------------------------------------------- }

constructor TContainerWriterBase.Create(const AFileName: string);
begin
  inherited Create;
  FStream := TCore_FileStream.Create(AFileName, fmCreate);
  FOwnsStream := True;
  FLastError := '';
  ResetTracks;
end;

constructor TContainerWriterBase.Create(AStream: TCore_Stream;
  AOwnStream: Boolean);
begin
  inherited Create;
  FStream := AStream;
  FOwnsStream := AOwnStream;
  FLastError := '';
  ResetTracks;
end;

destructor TContainerWriterBase.Destroy;
begin
  if FOwnsStream and (FStream <> nil) then
    FStream.Free;
  inherited Destroy;
end;

procedure TContainerWriterBase.ResetTracks;
var
  i: Integer;
begin
  FBegun := False;
  FFinished := False;
  for i := 0 to 1 do
    begin
      FTracks[i].Present := False;
      FTracks[i].Kind := tkVideo;
      FTracks[i].Codec := ckUnknown;
      FTracks[i].CodecClass := nil;
      FTracks[i].TrackID := 0;
      FTracks[i].Width := 0;
      FTracks[i].Height := 0;
      FTracks[i].FPSNum := 0;
      FTracks[i].FPSDen := 0;
      FTracks[i].SampleRate := 0;
      FTracks[i].Channels := 0;
      FTracks[i].BitrateKbps := 0;
      FTracks[i].Bitrate := 0;
      FTracks[i].Timescale := 0;
      FTracks[i].DefaultDuration := 0;
      FTracks[i].CodecPrivate := nil;
      FTracks[i].NextPTS := 0;
      FTracks[i].EndPTS := 0;
    end;
end;

procedure TContainerWriterBase.AssignTrackIDs;
var
  nextID: Integer;
begin
  nextID := 1;
  if FTracks[0].Present then
    begin
      FTracks[0].TrackID := nextID;
      Inc(nextID);
    end;
  if FTracks[1].Present then
    begin
      FTracks[1].TrackID := nextID;
      Inc(nextID);
    end;
end;

function TContainerWriterBase.EnsureBegun: Boolean;
begin
  Result := False;
  if FBegun then
    begin
      Result := True;
      Exit;
    end;
  if FStream = nil then
    begin
      FLastError := 'output stream is nil';
      Exit;
    end;
  if not DoBeginFile then
    Exit;
  FBegun := True;
  Result := True;
end;

function TContainerWriterBase.SetVideoTrack(
  ACodecClass: TContainerVideoCodecClass; AWidth, AHeight, AFPSNum,
  AFPSDen: Integer; const ACodecPrivate: TBytes): Boolean;
begin
  Result := False;
  if FBegun then
    begin
      FLastError := 'video track cannot be configured after samples were written';
      Exit;
    end;
  if ACodecClass = nil then
    begin
      FLastError := 'video codec class is nil';
      Exit;
    end;
  if (AWidth <= 0) or (AHeight <= 0) or (AFPSNum <= 0) or (AFPSDen <= 0) then
    begin
      FLastError := 'invalid video geometry or frame rate';
      Exit;
    end;
  if ACodecClass.RequiresCodecPrivate and (Length(ACodecPrivate) = 0) then
    begin
      FLastError := 'video codec private data (' +
        ACodecClass.ConfigBoxFourCC + ') is required';
      Exit;
    end;
  FTracks[0].Present := True;
  FTracks[0].Kind := tkVideo;
  FTracks[0].Codec := ACodecClass.Kind;
  FTracks[0].CodecClass := ACodecClass;
  FTracks[0].Width := AWidth;
  FTracks[0].Height := AHeight;
  FTracks[0].FPSNum := AFPSNum;
  FTracks[0].FPSDen := AFPSDen;
  FTracks[0].Timescale := AFPSNum;
  FTracks[0].DefaultDuration := AFPSDen;
  FTracks[0].CodecPrivate := ACodecPrivate;
  FTracks[0].NextPTS := 0;
  FTracks[0].EndPTS := 0;
  AssignTrackIDs;
  Result := True;
end;

function TContainerWriterBase.SetVideoTrack(ACodec: TCodecKind; AWidth,
  AHeight, AFPSNum, AFPSDen: Integer;
  const ACodecPrivate: TBytes): Boolean;
var
  cls: TContainerVideoCodecClass;
begin
  cls := FindVideoCodec(ACodec);
  if cls = nil then
    begin
      FLastError := 'unsupported video codec';
      Result := False;
      Exit;
    end;
  Result := SetVideoTrack(cls, AWidth, AHeight, AFPSNum, AFPSDen,
    ACodecPrivate);
end;

function TContainerWriterBase.SetAudioTrack(
  ACodecClass: TContainerAudioCodecClass; ASampleRate, AChannels,
  ABitrateKbps: Integer; const ACodecPrivate: TBytes): Boolean;
var
  err: string;
  dur: Int64;
begin
  Result := False;
  if FBegun then
    begin
      FLastError := 'audio track cannot be configured after samples were written';
      Exit;
    end;
  if ACodecClass = nil then
    begin
      FLastError := 'audio codec class is nil';
      Exit;
    end;
  if not ACodecClass.ValidateAudioParameters(ASampleRate, AChannels,
    ABitrateKbps, ACodecPrivate, err) then
    begin
      FLastError := err;
      Exit;
    end;
  dur := ACodecClass.AudioFrameDurationTicksForPrivate(ASampleRate, ACodecPrivate);
  if dur <= 0 then
    begin
      FLastError := 'audio codec returned an invalid default frame duration';
      Exit;
    end;
  FTracks[1].Present := True;
  FTracks[1].Kind := tkAudio;
  FTracks[1].Codec := ACodecClass.Kind;
  FTracks[1].CodecClass := ACodecClass;
  FTracks[1].SampleRate := ASampleRate;
  FTracks[1].Channels := AChannels;
  FTracks[1].BitrateKbps := ABitrateKbps;
  FTracks[1].Bitrate := Int64(ABitrateKbps) * 1000;
  FTracks[1].Timescale := ASampleRate;
  FTracks[1].DefaultDuration := dur;
  FTracks[1].CodecPrivate := ACodecPrivate;
  FTracks[1].NextPTS := 0;
  FTracks[1].EndPTS := 0;
  AssignTrackIDs;
  Result := True;
end;

function TContainerWriterBase.SetAudioTrack(
  ACodecClass: TContainerAudioCodecClass; ASampleRate, AChannels,
  ABitrateKbps: Integer): Boolean;
begin
  Result := SetAudioTrack(ACodecClass, ASampleRate, AChannels, ABitrateKbps, nil);
end;

function TContainerWriterBase.SetAudioTrackMP3(ASampleRate, AChannels,
  ABitrateKbps: Integer): Boolean;
begin
  Result := SetAudioTrack(TMP3AudioCodec, ASampleRate, AChannels,
    ABitrateKbps, nil);
end;

function TContainerWriterBase.AddSample(ATrack: Integer;
  AData: PByte; ASize: Int64; APTS, ADuration: Int64; AKey: Boolean): Boolean;
begin
  Result := False;
  if FFinished then
    begin
      FLastError := 'writer is already finished';
      Exit;
    end;
  if (ATrack < 0) or (ATrack > 1) or (not FTracks[ATrack].Present) then
    begin
      FLastError := 'track is not configured';
      Exit;
    end;
  if APTS < 0 then
    begin
      FLastError := 'sample PTS cannot be negative';
      Exit;
    end;
  if ADuration <= 0 then
    begin
      FLastError := 'sample duration must be positive';
      Exit;
    end;
  if (AData = nil) or (ASize <= 0) then
    begin
      FLastError := 'sample payload is empty';
      Exit;
    end;
  if ASize > High(LongInt) then
    begin
      FLastError := 'sample payload is too large';
      Exit;
    end;
  if not EnsureBegun then
    Exit;
  if not DoAddSample(ATrack, AData, ASize, APTS, ADuration, AKey) then
    Exit;
  if APTS + ADuration > FTracks[ATrack].EndPTS then
    FTracks[ATrack].EndPTS := APTS + ADuration;
  if APTS + ADuration > FTracks[ATrack].NextPTS then
    FTracks[ATrack].NextPTS := APTS + ADuration;
  Result := True;
end;

function TContainerWriterBase.AddVideoSample(AData: PByte; ASize: Int64;
  APTS, ADuration: Int64; AKey: Boolean): Boolean;
begin
  Result := AddSample(0, AData, ASize, APTS, ADuration, AKey);
end;

function TContainerWriterBase.AddVideoFrame(AData: PByte; ASize: Int64;
  AKey: Boolean): Boolean;
var
  pts, dur: Int64;
begin
  if not FTracks[0].Present then
    begin
      FLastError := 'video track is not configured';
      Result := False;
      Exit;
    end;
  pts := FTracks[0].NextPTS;
  dur := FTracks[0].DefaultDuration;
  Result := AddSample(0, AData, ASize, pts, dur, AKey);
end;

function TContainerWriterBase.AddAudioSample(AData: PByte; ASize: Int64;
  APTS, ADuration: Int64): Boolean;
begin
  Result := AddSample(1, AData, ASize, APTS, ADuration, True);
end;

function TContainerWriterBase.AddAudioFrame(AData: PByte;
  ASize: Int64): Boolean;
var
  pts, dur: Int64;
begin
  if not FTracks[1].Present then
    begin
      FLastError := 'audio track is not configured';
      Result := False;
      Exit;
    end;
  pts := FTracks[1].NextPTS;
  dur := FTracks[1].DefaultDuration;
  Result := AddSample(1, AData, ASize, pts, dur, True);
end;

function TContainerWriterBase.UpdateAudioCodecPrivate(
  const ACodecPrivate: TBytes): Boolean;
begin
  Result := False;
  if FFinished then
    begin
      FLastError := 'writer is already finished';
      Exit;
    end;
  if not FTracks[1].Present then
    begin
      FLastError := 'audio track is not configured';
      Exit;
    end;
  if Length(ACodecPrivate) = 0 then
    begin
      FLastError := 'audio codec private is empty';
      Exit;
    end;
  FTracks[1].CodecPrivate := BytesCopy(ACodecPrivate, 0, Length(ACodecPrivate));
  Result := True;
end;

function TContainerWriterBase.Finish: Boolean;
begin
  Result := False;
  if FFinished then
    begin
      FLastError := 'writer is already finished';
      Exit;
    end;
  if not DoFinish then
    Exit;
  FFinished := True;
  Result := True;
end;

{ -------------------------------------------------------------------------- }
{ TContainerReaderBase                                                        }
{ -------------------------------------------------------------------------- }

constructor TContainerReaderBase.Create;
begin
  inherited Create;
  FOpened := False;
  FLastError := '';
end;

end.
