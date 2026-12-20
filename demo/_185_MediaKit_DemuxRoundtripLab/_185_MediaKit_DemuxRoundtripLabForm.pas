unit _185_MediaKit_DemuxRoundtripLabForm;

{ Demo 185 - MediaKit Demux & Round-trip.
  Encodes an MP4 (H.264 + MP3), demuxes it to elementary streams, inspects
  the raw outputs, then muxes them back into an MKV and reads it again. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Forms, Controls,
  MediaKitDemoBase, MediaKitDemoMedia,
  MediaKit.Container.Types, MediaKit.Container;

type
  TDemuxRoundtripLabForm = class(TMediaKitDemoForm)
  private
    procedure ActionRunAll(Sender: TObject);
  public
    constructor Create(AOwner: TComponent); override;
    function RunSmoke: Integer; override;
  end;

implementation

function HasAnnexBStartCode(const AData: TBytes): Boolean;
var
  i: Integer;
begin
  Result := False;
  for i := 0 to Length(AData) - 5 do
    if (AData[i] = 0) and (AData[i + 1] = 0) and (AData[i + 2] = 1) then
      begin
        Result := True;
        Exit;
      end;
end;

function HasH264NalType(const AData: TBytes; AType: Integer): Boolean;
var
  i: Integer;
begin
  Result := False;
  i := 0;
  while i + 3 < Length(AData) do
    begin
      if (AData[i] = 0) and (AData[i + 1] = 0) and (AData[i + 2] = 1) then
        begin
          if ((i + 3) < Length(AData)) and
            ((AData[i + 3] and $1F) = AType) then
            begin
              Result := True;
              Exit;
            end;
          i := i + 4;
        end
      else
        Inc(i);
    end;
end;

constructor TDemuxRoundtripLabForm.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  SetupDemo('MediaKit Demux & Round-trip Lab',
    'Demux MP4 to raw H.264/MP3, validate elementary streams, then remux to MKV',
    'Prove that MediaKit container output is losslessly demuxable and remuxable by its own raw muxer.',
    'Click "Run All Checks" to encode, demux, validate and remux the synthetic clip (or use "-smoke").');
  AddButton('Run All Checks', @ActionRunAll);
end;

procedure TDemuxRoundtripLabForm.ActionRunAll(Sender: TObject);
var
  src, videoRaw, audioRaw, remuxFile, err, desc: string;
  ok, foundV, foundA: Boolean;
  vData: TBytes;
  codec: TCodecKind;
  rd: TContainerReader;
  i, tc: Integer;
  ti: TContainerTrackInfo;
begin
  BeginRun('Demux Round-trip Full Check');
  src := ExePath('_source.mp4');
  videoRaw := ExePath('_demux_video.h264');
  audioRaw := ExePath('_demux_audio.mp3');
  remuxFile := ExePath('_remux.mkv');

  ok := BuildDemoMedia(src, cfMP4, ckH264, ckMP3, 128, 96, 15, 15, err);
  Check(ok, 'synthetic MP4 encode', err);
  if not ok then
    begin
      EndRun;
      Exit;
    end;
  LogLine(Format('source MP4: %d bytes', [FileSizeOf(src)]));

  DeleteFile(videoRaw);
  DeleteFile(audioRaw);
  ok := ContainerDemuxFile(src, videoRaw, audioRaw, err);
  Check(ok, 'ContainerDemuxFile', err);
  Check(FileExists(videoRaw) and (FileSizeOf(videoRaw) > 0), 'raw video written',
    IntToStr(FileSizeOf(videoRaw)) + ' bytes');
  Check(FileExists(audioRaw) and (FileSizeOf(audioRaw) > 0), 'raw audio written',
    IntToStr(FileSizeOf(audioRaw)) + ' bytes');

  ok := ReadFileAsBytes(videoRaw, vData);
  Check(ok and HasAnnexBStartCode(vData), 'raw H.264 has Annex-B start code',
    Format('%d bytes', [Length(vData)]));
  Check(HasH264NalType(vData, 7) and HasH264NalType(vData, 8),
    'H.264 SPS/PPS present in demux output', 'SPS type 7 + PPS type 8');

  codec := ckUnknown;
  ok := ContainerDetectRawAudioFile(audioRaw, codec);
  Check(ok and (codec = ckMP3), 'ContainerDetectRawAudioFile', CodecKindName(codec));

  DeleteFile(remuxFile);
  ok := ContainerMuxRawFiles(cfMKV, videoRaw, audioRaw, remuxFile, 15, 1, err);
  Check(ok, 'ContainerMuxRawFiles -> MKV', err);
  Check(FileSizeOf(remuxFile) > 0, 'remuxed MKV written', IntToStr(FileSizeOf(remuxFile)) + ' bytes');
  ok := ContainerProbeFile(remuxFile, desc);
  Check(ok, 'probe remuxed MKV', desc);

  rd := TContainerReader.Create;
  try
    ok := rd.OpenFile(remuxFile);
    Check(ok, 'reader opens remuxed MKV', rd.LastError);
    foundV := False;
    foundA := False;
    if ok then
      begin
        tc := rd.TrackCount;
        LogLine(Format('remuxed MKV tracks=%d format=%s', [tc, ContainerFormatName(rd.Format)]));
        for i := 0 to tc - 1 do
          begin
            ti := rd.TrackInfo(i);
            LogLine(Format('  track[%d] kind=%s codec=%s samples=%d',
              [i, BoolToStr(ti.Kind = tkVideo, 'video', 'audio'), ti.CodecName,
               rd.SampleCount(i)]));
            if ti.Kind = tkVideo then
              begin
                foundV := (ti.Codec = ckH264) and (rd.SampleCount(i) = 15);
                Check(foundV, 'remuxed video track', Format('%s samples=%d', [ti.CodecName, rd.SampleCount(i)]));
              end
            else if ti.Kind = tkAudio then
              begin
                foundA := (ti.Codec = ckMP3) and (rd.SampleCount(i) > 0);
                Check(foundA, 'remuxed audio track', Format('%s samples=%d', [ti.CodecName, rd.SampleCount(i)]));
              end;
          end;
        Check(foundV and foundA, 'remuxed MKV has both tracks', BoolToStr(foundV and foundA, True));
      end;
  finally
    rd.Free;
  end;
  EndRun;
end;

function TDemuxRoundtripLabForm.RunSmoke: Integer;
begin
  ActionRunAll(nil);
  if FailCount = 0 then
    Result := 0
  else
    Result := 1;
end;

end.