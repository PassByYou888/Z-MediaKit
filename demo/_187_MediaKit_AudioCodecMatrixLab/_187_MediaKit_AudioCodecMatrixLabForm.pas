unit _187_MediaKit_AudioCodecMatrixLabForm;

{ Demo 187 - MediaKit Audio Codec Matrix.
  Encodes the same synthetic tone with all four audio codecs supported by
  the container pipeline (MP3, AAC, FLAC, Opus), including a native .flac
  file, then probes and re-reads every output. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Forms, Controls,
  MediaKitDemoBase, MediaKitDemoMedia,
  MediaKit.Container.Types, MediaKit.Container;

type
  TAudioCodecMatrixLabForm = class(TMediaKitDemoForm)
  private
    procedure ActionRunAll(Sender: TObject);
    function VerifyOne(const AFileName, ALabel: string;
      AFormat: TContainerFormat; AVideoCodec, AAudioCodec: TCodecKind): Boolean;
  public
    constructor Create(AOwner: TComponent); override;
    function RunSmoke: Integer; override;
  end;

implementation

constructor TAudioCodecMatrixLabForm.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  SetupDemo('MediaKit Audio Codec Matrix',
    'MP3, AAC, FLAC and Opus encoded into MP4/MKV/native FLAC through TContainerEncoder',
    'Show every audio codec path of the container layer using one synthetic tone and moving test pattern.',
    'Click "Run All Checks" to encode and verify all four outputs (or use "-smoke").');
  AddButton('Run All Checks', @ActionRunAll);
end;

function TAudioCodecMatrixLabForm.VerifyOne(const AFileName, ALabel: string;
  AFormat: TContainerFormat; AVideoCodec, AAudioCodec: TCodecKind): Boolean;
var
  err, desc: string;
  rd: TContainerReader;
  i, tc: Integer;
  ti: TContainerTrackInfo;
  foundA, foundV, ok: Boolean;
begin
  Result := False;
  ok := BuildDemoMedia(AFileName, AFormat, AVideoCodec, AAudioCodec,
    128, 96, 15, 15, err);
  Check(ok, ALabel + ' encode', err);
  if not ok then
    Exit;
  LogLine(Format('%s: %d bytes -> %s', [ALabel, FileSizeOf(AFileName), ExtractFileName(AFileName)]));
  ok := ContainerProbeFile(AFileName, desc);
  Check(ok, ALabel + ' probe', desc);
  if not ok then
    Exit;

  rd := TContainerReader.Create;
  try
    ok := rd.OpenFile(AFileName);
    Check(ok, ALabel + ' reader open', rd.LastError);
    if not ok then
      Exit;
    tc := rd.TrackCount;
    foundV := False;
    foundA := False;
    for i := 0 to tc - 1 do
      begin
        ti := rd.TrackInfo(i);
        LogLine(Format('  track[%d] kind=%s codec=%s samples=%d rate=%d ch=%d bitrate=%d',
          [i, BoolToStr(ti.Kind = tkVideo, 'video', 'audio'), ti.CodecName,
           rd.SampleCount(i), ti.SampleRate, ti.Channels, ti.Bitrate]));
        if ti.Kind = tkVideo then
          foundV := (ti.Codec = AVideoCodec) and (rd.SampleCount(i) = 15)
        else
          foundA := (ti.Codec = AAudioCodec) and (rd.SampleCount(i) > 0);
      end;
    Check(foundA, ALabel + ' audio track', CodecKindName(AAudioCodec));
    if AVideoCodec = ckUnknown then
      Check((tc = 1) and not foundV, ALabel + ' audio-only container', '1 track')
    else
      Check(foundV and (tc = 2), ALabel + ' video+audio container',
        Format('%s + %s', [CodecKindName(AVideoCodec), CodecKindName(AAudioCodec)]));
    Result := foundA and ((AVideoCodec = ckUnknown) or foundV);
  finally
    rd.Free;
  end;
end;

procedure TAudioCodecMatrixLabForm.ActionRunAll(Sender: TObject);
begin
  BeginRun('Audio Codec Matrix Full Check');
  VerifyOne(ExePath('_matrix_mp3.mp4'), 'MP3 in MP4', cfMP4, ckH264, ckMP3);
  VerifyOne(ExePath('_matrix_aac.mkv'), 'AAC in MKV', cfMKV, ckH265, ckAAC);
  VerifyOne(ExePath('_matrix_flac.flac'), 'FLAC native', cfFLAC, ckUnknown, ckFLAC);
  VerifyOne(ExePath('_matrix_opus.mkv'), 'Opus in MKV', cfMKV, ckH264, ckOpus);
  EndRun;
end;

function TAudioCodecMatrixLabForm.RunSmoke: Integer;
begin
  ActionRunAll(nil);
  if FailCount = 0 then
    Result := 0
  else
    Result := 1;
end;

end.