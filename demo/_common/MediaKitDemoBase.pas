unit MediaKitDemoBase;

{ Shared LCL shell for the Z-MediaKit demo suite.
  Every demo gets the same readable layout: a title header, a Purpose /
  Click-path brief panel, an action button bar, a monospaced log view and a
  status line. Text is at least 12 pt so screenshots stay legible.
  The form writes <exe_prefix>_run.log and <exe_prefix>_screen.png next to
  the executable on close or when EndRun is called. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Forms, Controls, StdCtrls, ExtCtrls, Graphics, LCLType,
  Z.MemoryRaster;

type
  TMediaKitDemoForm = class(TForm)
  private
    FStack: TPanel;
    FHeader: TPanel;
    FTitleLabel: TLabel;
    FSubTitleLabel: TLabel;
    FBriefPanel: TPanel;
    FBriefLabel: TLabel;
    FControlPanel: TPanel;
    FStatusPanel: TPanel;
    FStatusLabel: TLabel;
    FMemo: TMemo;
    FPreviewHost: TPanel;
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
  Caption := 'Z-MediaKit Demo';
  ClientWidth := 1100;
  ClientHeight := 760;
  Position := poScreenCenter;
  Font.Name := 'Segoe UI';
  Font.Height := -16;
  Constraints.MinWidth := 900;
  Constraints.MinHeight := 620;
  OnClose := @HandleClose;

  FLogPath := ExePath('_run.log');
  FShotPath := ExePath('_screen.png');
  FSaved := False;
  FPassCount := 0;
  FFailCount := 0;
  FButtonCount := 0;

  FStack := TPanel.Create(Self);
  FStack.Parent := Self;
  FStack.Align := alTop;
  FStack.Height := 240;
  FStack.BevelOuter := bvNone;
  FStack.Color := clWhite;
  FStack.ParentColor := False;

  FHeader := TPanel.Create(Self);
  FHeader.Parent := FStack;
  FHeader.Left := 0;
  FHeader.Top := 0;
  FHeader.Width := ClientWidth;
  FHeader.Height := 84;
  FHeader.Anchors := [akLeft, akTop, akRight];
  FHeader.BevelOuter := bvNone;
  FHeader.Color := RGBToColor(23, 50, 82);
  FHeader.ParentColor := False;

  FTitleLabel := TLabel.Create(Self);
  FTitleLabel.Parent := FHeader;
  FTitleLabel.Left := 18;
  FTitleLabel.Top := 6;
  FTitleLabel.Width := 1060;
  FTitleLabel.Height := 38;
  FTitleLabel.Anchors := [akLeft, akTop, akRight];
  FTitleLabel.AutoSize := False;
  FTitleLabel.Font.Name := 'Segoe UI';
  FTitleLabel.Font.Height := -28;
  FTitleLabel.Font.Style := [fsBold];
  FTitleLabel.Font.Color := clWhite;
  FTitleLabel.ParentFont := False;

  FSubTitleLabel := TLabel.Create(Self);
  FSubTitleLabel.Parent := FHeader;
  FSubTitleLabel.Left := 20;
  FSubTitleLabel.Top := 48;
  FSubTitleLabel.Width := 1060;
  FSubTitleLabel.Height := 28;
  FSubTitleLabel.Anchors := [akLeft, akTop, akRight];
  FSubTitleLabel.AutoSize := False;
  FSubTitleLabel.Font.Name := 'Segoe UI';
  FSubTitleLabel.Font.Height := -16;
  FSubTitleLabel.Font.Color := RGBToColor(220, 232, 245);
  FSubTitleLabel.ParentFont := False;

  FBriefPanel := TPanel.Create(Self);
  FBriefPanel.Parent := FStack;
  FBriefPanel.Left := 0;
  FBriefPanel.Top := 84;
  FBriefPanel.Width := ClientWidth;
  FBriefPanel.Height := 92;
  FBriefPanel.Anchors := [akLeft, akTop, akRight];
  FBriefPanel.BevelOuter := bvNone;
  FBriefPanel.Color := RGBToColor(242, 245, 249);
  FBriefPanel.ParentColor := False;

  FBriefLabel := TLabel.Create(Self);
  FBriefLabel.Parent := FBriefPanel;
  FBriefLabel.Left := 18;
  FBriefLabel.Top := 8;
  FBriefLabel.Width := ClientWidth - 36;
  FBriefLabel.Height := 78;
  FBriefLabel.Anchors := [akLeft, akTop, akRight];
  FBriefLabel.AutoSize := False;
  FBriefLabel.WordWrap := True;
  FBriefLabel.Font.Name := 'Segoe UI';
  FBriefLabel.Font.Height := -16;
  FBriefLabel.Font.Color := RGBToColor(24, 32, 44);
  FBriefLabel.ParentFont := False;

  FControlPanel := TPanel.Create(Self);
  FControlPanel.Parent := FStack;
  FControlPanel.Left := 0;
  FControlPanel.Top := 176;
  FControlPanel.Width := ClientWidth;
  FControlPanel.Height := 64;
  FControlPanel.Anchors := [akLeft, akTop, akRight];
  FControlPanel.BevelOuter := bvLowered;
  FControlPanel.Color := RGBToColor(250, 250, 250);
  FControlPanel.ParentColor := False;

  FStatusPanel := TPanel.Create(Self);
  FStatusPanel.Parent := Self;
  FStatusPanel.Align := alBottom;
  FStatusPanel.Height := 32;
  FStatusPanel.BevelOuter := bvLowered;
  FStatusPanel.Color := RGBToColor(236, 240, 245);
  FStatusPanel.ParentColor := False;

  FStatusLabel := TLabel.Create(Self);
  FStatusLabel.Parent := FStatusPanel;
  FStatusLabel.Left := 12;
  FStatusLabel.Top := 0;
  FStatusLabel.Width := ClientWidth - 24;
  FStatusLabel.Height := 30;
  FStatusLabel.Anchors := [akLeft, akTop, akRight];
  FStatusLabel.AutoSize := False;
  FStatusLabel.Layout := tlCenter;
  FStatusLabel.Caption := 'Ready.';

  FMemo := TMemo.Create(Self);
  FMemo.Parent := Self;
  FMemo.Align := alClient;
  FMemo.BorderStyle := bsNone;
  FMemo.Color := clWhite;
  FMemo.Font.Name := 'Consolas';
  FMemo.Font.Height := -16;
  FMemo.ParentFont := False;
  FMemo.ReadOnly := True;
  FMemo.ScrollBars := ssAutoBoth;
  FMemo.WordWrap := False;
  FMemo.TabOrder := 0;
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
var
  LWidth: Integer;
begin
  Result := TButton.Create(Self);
  Result.Parent := FControlPanel;
  LWidth := 236;
  Result.Left := 10 + FButtonCount * (LWidth + 8);
  Result.Top := 9;
  Result.Width := LWidth;
  Result.Height := 46;
  Result.Anchors := [akLeft, akTop];
  Result.Font.Name := 'Segoe UI';
  Result.Font.Height := -16;
  Result.ParentFont := False;
  Result.Caption := ACaption;
  Result.OnClick := AHandler;
  Inc(FButtonCount);
end;

function TMediaKitDemoForm.EnablePreview(const ACaption: string;
  AWidth: Integer): TPanel;
var
  LLabel: TLabel;
begin
  FPreviewHost := TPanel.Create(Self);
  FPreviewHost.Parent := Self;
  FPreviewHost.Width := AWidth;
  FPreviewHost.BevelOuter := bvLowered;
  FPreviewHost.Color := RGBToColor(12, 18, 28);
  FPreviewHost.ParentColor := False;

  LLabel := TLabel.Create(Self);
  LLabel.Parent := FPreviewHost;
  LLabel.Align := alTop;
  LLabel.Height := 30;
  LLabel.Alignment := taCenter;
  LLabel.Layout := tlCenter;
  LLabel.AutoSize := False;
  LLabel.Caption := ACaption;
  LLabel.Font.Name := 'Segoe UI';
  LLabel.Font.Height := -16;
  LLabel.Font.Style := [fsBold];
  LLabel.Font.Color := clWhite;
  LLabel.ParentFont := False;

  Result := TPanel.Create(Self);
  Result.Parent := FPreviewHost;
  Result.Align := alClient;
  Result.BevelOuter := bvNone;
  Result.Color := RGBToColor(8, 12, 20);
  Result.ParentColor := False;

  FMemo.Align := alNone;
  FPreviewHost.Align := alRight;
  FMemo.Align := alClient;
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
                  LPreview := FPreviewHost.ClientToScreen(Point(0, 30));
                  LRect.Left := LPreview.X - LOrigin.X;
                  LRect.Top := LPreview.Y - LOrigin.Y;
                  LRect.Right := LRect.Left + FPreviewHost.ClientWidth;
                  LRect.Bottom := LRect.Top + FPreviewHost.ClientHeight - 30;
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