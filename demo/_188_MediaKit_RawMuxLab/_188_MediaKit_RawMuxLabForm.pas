unit _188_MediaKit_RawMuxLabForm;

{ Demo 188 - MediaKit Raw Muxer Lab.
  Demuxes a synthetic MKV to elementary streams, then rebuilds an MP4 with
  the explicit-codec ContainerMuxRawFilesEx entry point and an MKV with the
  auto-detecting ContainerMuxRawFiles entry point. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Forms, Controls,
  MediaKitDemoBase, MediaKitDemoMedia,
  MediaKit.Container.Types, MediaKit.Container;

type
  TRawMuxLabForm = class(TMediaKitDemoForm)
  private
    procedure ActionRunAll(Sender: TObject);
    function VerifyMuxed(const AFileName, ALabel: string;
      AExpectedFormat: TContainerFormat): Boolean;
  public
    constructor Create(AOwner: TComponent); override;
    function RunSmoke: Integer; override;
  end;

implementation

constructor TRawMuxLabForm.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  SetupDemo('MediaKit Raw Muxer Lab',
    'ContainerMuxRawFilesEx (explicit audio codec) and ContainerMuxRawFiles (auto-detect) on raw H.264 + MP3',
    'Check the file-level raw muxing entry points that external tools and scripts call directly.',
    'Click "Run All Checks" to demux a synthetic MKV and rebuild MP4 + MKV outputs (or "-smoke").');
  AddButton('Run All Checks', @ActionRunAll);
end;

function TRawMuxLabForm.VerifyMuxed(const AFileName, ALabel: string;
  AExpectedFormat: TContainerFormat): Boolean;
var
  desc: string;
  fmt: TContainerFormat;
  ok: Boolean;
  rd: TContainerReader;
  i, tc: Integer;
  ti: TContainerTrackInfo;
  hasV, hasA: Boolean;
begin
  Result := False;
  ok := FileExists(AFileName) and (FileSizeOf(AFileName) > 0);
  Check(ok, ALabel + ' file written', IntToStr(FileSizeOf(AFileName)) + ' bytes');
  if not ok then
    Exit;
  ok := ContainerProbeFile(AFileName, desc);
  Check(ok, ALabel + ' probe', desc);
  ok := ContainerDetectFileFormat(AFileName, fmt);
  Check(ok and (fmt = AExpectedFormat), ALabel + ' detect format', ContainerFormatName(fmt));
  if not ok then
    Exit;

  rd := TContainerReader.Create;
  try
    ok := rd.OpenFile(AFileName);
    Check(ok, ALabel + ' reader open', rd.LastError);
    if not ok then
      Exit;
    hasV := False;
    hasA := False;
    tc := rd.TrackCount;
    for i := 0 to tc - 1 do
      begin
        ti := rd.TrackInfo(i);
        LogLine(Format('  %s track[%d] %s samples=%d', [ALabel, i, ti.CodecName, rd.SampleCount(i)]));
        if ti.Kind = tkVideo then
          hasV := (ti.Codec = ckH264) and (rd.SampleCount(i) = 15)
        else if ti.Kind = tkAudio then
          hasA := (ti.Codec = ckMP3) and (rd.SampleCount(i) > 0);
      end;
    Check(hasV and hasA and (tc = 2), ALabel + ' tracks', 'H.264 + MP3, 15 video samples');
    Result := hasV and hasA;
  finally
    rd.Free;
  end;
end;

procedure TRawMuxLabForm.ActionRunAll(Sender: TObject);
var
  src, videoRaw, audioRaw, outMp4, outMkv, err: string;
  ok: Boolean;
  codec: TCodecKind;
begin
  BeginRun('Raw Muxer Full Check');
  src := ExePath('_raw_source.mkv');
  videoRaw := ExePath('_raw_video.h264');
  audioRaw := ExePath('_raw_audio.mp3');
  outMp4 := ExePath('_raw_rebuilt.mp4');
  outMkv := ExePath('_raw_rebuilt.mkv');

  ok := BuildDemoMedia(src, cfMKV, ckH264, ckMP3, 128, 96, 15, 15, err);
  Check(ok, 'synthetic MKV encode', err);
  if not ok then
    begin
      EndRun;
      Exit;
    end;

  ok := ContainerDemuxFile(src, videoRaw, audioRaw, err);
  Check(ok, 'demux source MKV', err);
  if not ok then
    begin
      EndRun;
      Exit;
    end;
  LogLine(Format('raw outputs: video=%d bytes audio=%d bytes',
    [FileSizeOf(videoRaw), FileSizeOf(audioRaw)]));

  codec := ckUnknown;
  ok := ContainerDetectRawAudioFile(audioRaw, codec);
  Check(ok and (codec = ckMP3), 'raw audio auto-detect', CodecKindName(codec));

  DeleteFile(outMp4);
  ok := ContainerMuxRawFilesEx(cfMP4, videoRaw, audioRaw, outMp4, 15, 1, ckMP3, err);
  Check(ok, 'MuxRawFilesEx(cfMP4, ckMP3)', err);
  VerifyMuxed(outMp4, 'MP4', cfMP4);

  DeleteFile(outMkv);
  ok := ContainerMuxRawFiles(cfMKV, videoRaw, audioRaw, outMkv, 15, 1, err);
  Check(ok, 'MuxRawFiles(cfMKV, auto MP3)', err);
  VerifyMuxed(outMkv, 'MKV', cfMKV);

  EndRun;
end;

function TRawMuxLabForm.RunSmoke: Integer;
begin
  ActionRunAll(nil);
  if FailCount = 0 then
    Result := 0
  else
    Result := 1;
end;

end.