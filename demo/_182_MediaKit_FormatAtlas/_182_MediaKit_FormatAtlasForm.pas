unit _182_MediaKit_FormatAtlasForm;

{ Demo 182 - MediaKit Format Atlas.
  Browses the FormatCenter registry (formats, extensions, MIME types, codec
  capability matrix) and exercises magic-header detection plus lookup APIs. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Forms, Controls,
  MediaKitDemoBase, MediaKit.Container.Types, MediaKit.FormatCenter;

type
  TFormatAtlasForm = class(TMediaKitDemoForm)
  private
    procedure ActionRunAll(Sender: TObject);
    procedure ActionDetect(Sender: TObject);
    function DetectSamples(out ADetail: string): Integer;
  public
    constructor Create(AOwner: TComponent); override;
    function RunSmoke: Integer; override;
  end;

implementation

constructor TFormatAtlasForm.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  SetupDemo('MediaKit Format Atlas',
    'FormatCenter registry, extension/MIME lookup, magic-header sniffing and codec compatibility',
    'Browse every media profile known to Z-MediaKit and verify its lookup and detection rules.',
    'Click "Run All Checks" to scan the registry, sniff sample headers and test the codec matrix (or use "-smoke").');
  AddButton('Run All Checks', @ActionRunAll);
  AddButton('Detect Magic Headers', @ActionDetect);
end;

function TFormatAtlasForm.DetectSamples(out ADetail: string): Integer;
var
  h: TBytes;
  ok: Integer;

  procedure ClearH;
  begin
    SetLength(h, 64);
    FillChar(h[0], Length(h), 0);
  end;

  function Put(Offset: Integer; const S: string): Boolean;
  var
    i: Integer;
  begin
    for i := 1 to Length(S) do
      h[Offset + i - 1] := Ord(S[i]);
    Result := True;
  end;

begin
  Result := 0;
  ok := 0;
  ADetail := '';

  ClearH;
  h[0] := $66; h[1] := $4C; h[2] := $61; h[3] := $43; // fLaC
  if FormatCenterDetect(h) = mffFLAC then Inc(ok);
  Put(0, 'RIFF'); Put(8, 'WAVE');
  if FormatCenterDetect(h) = mffWav then Inc(ok);
  ClearH;
  h[0] := $1A; h[1] := $45; h[2] := $DF; h[3] := $A3;
  if FormatCenterDetect(h) = mffMKV then Inc(ok);
  ClearH;
  Put(4, 'ftypisom');
  if FormatCenterDetect(h) = mffMP4 then Inc(ok);
  ClearH;
  Put(0, 'ID3');
  if FormatCenterDetect(h) = mffMP3 then Inc(ok);
  ClearH;
  h[0] := $FF; h[1] := $F1;
  if FormatCenterDetect(h) = mffAAC_ADTS then Inc(ok);
  ClearH;
  h[0] := $00; h[1] := $00; h[2] := $00; h[3] := $01; h[4] := $67;
  if FormatCenterDetect(h) = mffH264AnnexB then Inc(ok);
  ClearH;
  h[0] := $00; h[1] := $00; h[2] := $00; h[3] := $01; h[4] := $40; h[5] := $01;
  if FormatCenterDetect(h) = mffH265AnnexB then Inc(ok);

  Result := ok;
  ADetail := Format('%d/8 magic headers recognised', [ok]);
end;

procedure TFormatAtlasForm.ActionDetect(Sender: TObject);
var
  detail: string;
  n: Integer;
begin
  BeginRun('Magic Header Detection');
  n := DetectSamples(detail);
  LogLine('FormatCenterDetect on 8 representative headers:');
  LogLine('  fLaC / RIFF-WAVE / EBML / ftyp-isom / ID3 / ADTS / H.264 start code / H.265 start code');
  Check(n = 8, 'magic-headers', detail);
  EndRun;
end;

procedure TFormatAtlasForm.ActionRunAll(Sender: TObject);
var
  i, count, detected: Integer;
  info: TMediaFileFormatInfo;
  detail: string;
begin
  BeginRun('Format Atlas Full Check');
  count := FormatCenterCount;
  LogLine(Format('Registered media profiles: %d', [count]));
  Check(count >= 11, 'registry-count', IntToStr(count));

  for i := 0 to count - 1 do
    begin
      info := FormatCenterInfoByIndex(i);
      LogLine(Format('  %-13s ext=%-10s mime=%-14s codec=%-5s container=%s',
        [info.Name, info.CanonicalExtension, info.MimeType,
         CodecKindName(info.Codec), BoolToStr(info.HasContainerFormat, True)]));
    end;

  Check(FormatCenterFindByExtension('.mp4') = mffMP4, 'lookup ext .mp4', FormatCenterName(FormatCenterFindByExtension('.mp4')));
  Check(FormatCenterFindByExtension('mp4') = mffMP4, 'lookup bare ext mp4', 'mffMP4');
  Check(FormatCenterFindByExtension('.m4a') = mffM4A, 'lookup ext .m4a', 'mffM4A');
  Check(FormatCenterFindByExtension('movie.mkv') = mffMKV, 'lookup filename .mkv', 'mffMKV');
  Check(FormatCenterFindByMime('audio/flac') = mffFLAC, 'lookup mime audio/flac', 'mffFLAC');
  Check(FormatCenterSupportsCodec(mffMP4, ckH264) and
    FormatCenterSupportsCodec(mffMP4, ckOpus), 'MP4 codec capability', 'H.264 + Opus');
  Check(FormatCenterSupportsCodec(mffMKV, ckH265) and
    ContainerFormatSupportsCodec(cfFLAC, ckFLAC), 'MKV/FLAC capability', 'H.265 + FLAC');

  detected := DetectSamples(detail);
  Check(detected = 8, 'magic-headers', detail);
  LogLine('FormatCenterDump bytes: ' + IntToStr(Length(FormatCenterDump)));
  EndRun;
end;

function TFormatAtlasForm.RunSmoke: Integer;
begin
  ActionRunAll(nil);
  if FailCount = 0 then
    Result := 0
  else
    Result := 1;
end;

end.