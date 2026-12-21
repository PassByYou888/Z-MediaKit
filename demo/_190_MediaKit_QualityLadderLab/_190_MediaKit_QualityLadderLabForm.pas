unit _190_MediaKit_QualityLadderLabForm;

{ Demo 190 - MediaKit Quality Ladder Lab.
  Encodes the same synthetic H.264 + MP3 clip at QParam 22, 30 and 38 to
  show the rate/quality trade-off exposed by TContainerVideoEncodeSettings. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Forms, Controls,
  MediaKitDemoBase, MediaKitDemoMedia,
  MediaKit.Container.Types, MediaKit.Container;

type
  TQualityLadderLabForm = class(TMediaKitDemoForm)
  private
    procedure ActionRunAll(Sender: TObject);
  public
    constructor Create(AOwner: TComponent); override;
    function RunSmoke: Integer; override;
  end;

implementation

constructor TQualityLadderLabForm.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  SetupDemo('MediaKit Quality Ladder Lab',
    'Encode one synthetic clip at QParam 22 / 30 / 38 and compare output file sizes',
    'Visualise the QP ladder of the native H.264 + MP3 container encoder.',
    'Click "Run All Checks" to encode three quality points, probe each and compare sizes (or "-smoke").');
  AddButton('Run All Checks', @ActionRunAll);
end;

procedure TQualityLadderLabForm.ActionRunAll(Sender: TObject);
var
  qs: array[0..2] of Integer;
  files: array[0..2] of string;
  sizes: array[0..2] of Int64;
  i: Integer;
  err, desc: string;
  ok: Boolean;
begin
  BeginRun('Quality Ladder Full Check');
  qs[0] := 22; qs[1] := 30; qs[2] := 38;
  files[0] := ExePath('_q22.mp4');
  files[1] := ExePath('_q30.mp4');
  files[2] := ExePath('_q38.mp4');

  LogLine('QP sweep on H.264 128x96 @15fps, 15 frames + MP3 192 kbps:');
  for i := 0 to 2 do
    begin
      ok := BuildDemoMedia(files[i], cfMP4, ckH264, ckMP3, 128, 96, 15, 15, err, qs[i]);
      Check(ok, Format('QParam=%d encode', [qs[i]]), err);
      sizes[i] := FileSizeOf(files[i]);
      if ok then
        begin
          ok := ContainerProbeFile(files[i], desc);
          Check(ok, Format('QParam=%d probe', [qs[i]]), desc);
          LogLine(Format('  QParam %2d -> %d bytes', [qs[i], sizes[i]]));
        end
      else
        sizes[i] := 0;
    end;

  Check((sizes[0] > 0) and (sizes[1] > 0) and (sizes[2] > 0), 'all three outputs written',
    Format('%d / %d / %d bytes', [sizes[0], sizes[1], sizes[2]]));
  Check((sizes[2] > 0) and (sizes[2] < sizes[0]), 'QParam 38 smaller than QParam 22',
    Format('%d < %d', [sizes[2], sizes[0]]));
  Check((sizes[1] > 0) and (sizes[1] <= sizes[0]), 'QParam 30 <= QParam 22',
    Format('%d <= %d', [sizes[1], sizes[0]]));
  if sizes[0] > 0 then
    LogLine(Format('compression ratio Q22/Q38 = %.2fx', [sizes[0] / sizes[2]]));
  EndRun;
end;

function TQualityLadderLabForm.RunSmoke: Integer;
begin
  ActionRunAll(nil);
  if FailCount = 0 then
    Result := 0
  else
    Result := 1;
end;

end.