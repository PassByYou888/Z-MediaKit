unit MediaKitDemoBase;

{ Shared LCL shell for the Z-MediaKit demo suite.
  Every demo gets the same readable layout: a title header, a Purpose /
  Click-path brief panel, an action button bar, a monospaced log view and a
  status line. Text is at least 12 pt so screenshots stay legible.
  All standard controls, layout, fonts and colours live in the paired
  Lazarus Form Designer resource mediakitdemobase.lfm; this unit keeps only
  events, bindings and demo support logic.
  The form writes <exe_prefix>_run.log and <exe_prefix>_screen.png next to
  the executable on close or when EndRun is called. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Forms, Controls, StdCtrls, ExtCtrls, Graphics, LCLType,
  Z.MemoryRaster;

type
  TMediaKitDemoForm = class(TForm)
    FStack: TPanel;
    FHeader: TPanel;
    FTitleLabel: TLabel;
    FSubTitleLabel: TLabel;
    FBriefPanel: TPanel;
    FBriefLabel: TLabel;
    FControlPanel: TPanel;
    FBtnAction1: TButton;
    FBtnAction2: TButton;
    FStatusPanel: TPanel;
    FStatusLabel: TLabel;
    FMemo: TMemo;
    FPreviewHost: TPanel;
    FPreviewCaptionLabel: TLabel;
    FPreviewClientPanel: TPanel;
  private
    FPreviewRaster: TMRaster;
    FButtonCount: Integer;
    FPassCount: Integer;
    FFailCount: Integer;
    FSaved: Boolean;
    FLogPath: string;
    FShotPath: string;
    procedure HandleClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure ButtonClicked(Sender: TObject);
  protected
    procedure SetupDemo(const ATitle, ASubtitle, APurpose, AClickPath: string);
    function AddButton(const ACaption: string; AHandler: TNotifyEvent): TButton;
    procedure LogLine(const AText: string);
    procedure Check(AOk: Boolean; const AName, ADetail: string);
    procedure BeginRun(const AName: string);
    function EndRun: Boolean;
    procedure SaveOutputs;
    { Optional right-hand preview area used by the rendering demos. Returns a
      client-aligned panel below a caption bar; the caller parents its viewer
      control there. Existing text-only demos never call this. }
    function EnablePreview(const ACaption: string; AWidth: Integer = 560): TPanel;
    { The raster is borrowed (not owned) and is stamped over the preview area
      when SaveOutputs builds the form screenshot, because a GDI window capture
      cannot see an OpenGL surface. }
    procedure SetPreviewRaster(ARaster: TMRaster);
    property PassCount: Integer read FPassCount;
    property FailCount: Integer read FFailCount;
  public
    constructor Create(AOwner: TComponent); override;
    function RunSmoke: Integer; virtual; abstract;
  end;

function ExeFolder: string;
function ExePrefix: string;
function ExePath(const ASuffix: string): string;
function FileSizeOf(const AFileName: string): Int64;

implementation

{$R *.lfm}

function ExeFolder: string;
begin
  Result := ExtractFilePath(ParamStr(0));
end;

function ExePrefix: string;
begin
  Result := ChangeFileExt(ExtractFileName(ParamStr(0)), '');
end;

function ExePath(const ASuffix: string): string;
begin
  Result := ExeFolder + ExePrefix + ASuffix;
end;

function FileSizeOf(const AFileName: string): Int64;
var
  fs: TFileStream;
begin
  Result := 0;
  if not FileExists(AFileName) then
    Exit;
  fs := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
  try
    Result := fs.Size;
  finally
    fs.Free;
  end;
end;

constructor TMediaKitDemoForm.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  FLogPath := ExePath('_run.log');
  FShotPath := ExePath('_screen.png');
  FSaved := False;
  FPassCount := 0;
  FFailCount := 0;
  FButtonCount := 0;
  FMemo.Lines.Clear;
  OnClose := @HandleClose;
end;

procedure TMediaKitDemoForm.SetupDemo(const ATitle, ASubtitle, APurpose,
  AClickPath: string);
begin
  Caption := ATitle + ' - Z-MediaKit Demo';
  FTitleLabel.Caption := ATitle;
  FSubTitleLabel.Caption := ASubtitle;
  FBriefLabel.Caption := 'PURPOSE: ' + APurpose + LineEnding +
    'CLICK PATH: ' + AClickPath;
end;

function TMediaKitDemoForm.AddButton(const ACaption: string;
  AHandler: TNotifyEvent): TButton;
begin
  case FButtonCount of
    0: Result := FBtnAction1;
    1: Result := FBtnAction2;
  else
    raise Exception.Create('MediaKitDemoBase: at most two action buttons are designed');
  end;
  Inc(FButtonCount);
  Result.Caption := ACaption;
  Result.OnClick := AHandler;
  Result.Visible := True;
end;

function TMediaKitDemoForm.EnablePreview(const ACaption: string;
  AWidth: Integer): TPanel;
begin
  FPreviewCaptionLabel.Caption := ACaption;
  FPreviewHost.Width := AWidth;
  FPreviewHost.Visible := True;
  Result := FPreviewClientPanel;
end;

procedure TMediaKitDemoForm.ButtonClicked(Sender: TObject);
begin
  Application.ProcessMessages;
end;

procedure TMediaKitDemoForm.LogLine(const AText: string);
begin
  FMemo.Lines.Add(AText);
  try
    FMemo.Lines.SaveToFile(FLogPath + '.live');
  except
  end;
end;

procedure TMediaKitDemoForm.BeginRun(const AName: string);
begin
  FPassCount := 0;
  FFailCount := 0;
  FSaved := False;
  FMemo.Lines.Clear;
  LogLine('Z-MediaKit demo: ' + Caption);
  LogLine('ACTION: ' + AName);
  LogLine('------------------------------------------------------------');
  FStatusLabel.Caption := 'Running: ' + AName;
  Application.ProcessMessages;
end;

procedure TMediaKitDemoForm.Check(AOk: Boolean; const AName, ADetail: string);
var
  LTag: string;
begin
  if AOk then
    begin
      Inc(FPassCount);
      LTag := '[PASS] ';
    end
  else
    begin
      Inc(FFailCount);
      LTag := '[FAIL] ';
    end;
  if ADetail <> '' then
    LogLine(LTag + AName + ' | ' + ADetail)
  else
    LogLine(LTag + AName);
end;

function TMediaKitDemoForm.EndRun: Boolean;
begin
  LogLine('------------------------------------------------------------');
  LogLine(Format('SUMMARY pass=%d fail=%d', [FPassCount, FFailCount]));
  if FFailCount = 0 then
    FStatusLabel.Caption := Format('Done: %d checks passed.', [FPassCount])
  else
    FStatusLabel.Caption := Format('Done: %d passed, %d failed.', [FPassCount, FFailCount]);
  Repaint;
  Application.ProcessMessages;
  SaveOutputs;
  Result := FFailCount = 0;
end;

procedure TMediaKitDemoForm.SetPreviewRaster(ARaster: TMRaster);
begin
  FPreviewRaster := ARaster;
end;

procedure TMediaKitDemoForm.SaveOutputs;
var
  bmp: Graphics.TBitmap;
  png: Graphics.TPortableNetworkGraphic;
  LOrigin, LPreview: TPoint;
  LRect: TRect;
  LTmp: string;
  LPic: Graphics.TPortableNetworkGraphic;
begin
  if FSaved then
    Exit;
  FSaved := True;
  try
    FMemo.Lines.Add('');
    FMemo.Lines.Add(Format('SUMMARY pass=%d fail=%d', [FPassCount, FFailCount]));
    FMemo.Lines.SaveToFile(FLogPath);
    DeleteFile(FLogPath + '.live');
    FMemo.Lines.Delete(FMemo.Lines.Count - 1);
    FMemo.Lines.Delete(FMemo.Lines.Count - 1);
  except
  end;
  try
    if HandleAllocated then
      begin
        bmp := Graphics.TBitmap.Create;
        png := Graphics.TPortableNetworkGraphic.Create;
        try
          GetFormImage(bmp);
          if (bmp.Width > 0) and (bmp.Height > 0) then
            begin
              if (FPreviewHost <> nil) and (FPreviewRaster <> nil) and
                (FPreviewRaster.Width > 0) and (FPreviewRaster.Height > 0) then
                begin
                  LOrigin := Self.ClientToScreen(Point(0, 0));
                  LPreview := FPreviewClientPanel.ClientToScreen(Point(0, 0));
                  LRect := Rect(LPreview.X - LOrigin.X, LPreview.Y - LOrigin.Y,
                    LPreview.X - LOrigin.X + FPreviewClientPanel.ClientWidth,
                    LPreview.Y - LOrigin.Y + FPreviewClientPanel.ClientHeight);
                  if (LRect.Right > LRect.Left) and (LRect.Bottom > LRect.Top) then
                    begin
                      LTmp := FShotPath + '.preview.png';
                      FPreviewRaster.SaveToFile(LTmp);
                      if FileExists(LTmp) then
                        begin
                          LPic := Graphics.TPortableNetworkGraphic.Create;
                          try
                            LPic.LoadFromFile(LTmp);
                            bmp.Canvas.StretchDraw(LRect, LPic);
                          finally
                            LPic.Free;
                            DeleteFile(LTmp);
                          end;
                        end;
                    end;
                end;
              png.Assign(bmp);
              png.SaveToFile(FShotPath);
            end;
        finally
          png.Free;
          bmp.Free;
        end;
      end;
  except
  end;
end;

procedure TMediaKitDemoForm.HandleClose(Sender: TObject;
  var CloseAction: TCloseAction);
begin
  SaveOutputs;
end;

end.