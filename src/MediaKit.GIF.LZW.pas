{ GIF LZW encoder and decoder - pure Pascal, no lookup tables or C helpers.

  GIF packs LZW codes LSB-first into a byte stream, uses variable code width
  from (minCodeSize + 1) up to 12 bits, reserves two codes (Clear and EOI)
  above the 1 shl minCodeSize literal codes, and starts a fresh code width
  every time the dictionary reaches a power of two. The encoder clears the
  dictionary (and emits a Clear code at the current width) when all 4096
  codes are used.

  GIFLZWEncode takes palette indices (each value must be < 1 shl minCodeSize)
  and returns the raw code stream. GIFLZWDecode consumes the concatenated
  payload of the image data sub-blocks (sub-block length bytes and the
  terminator already removed) and returns the decoded palette indices.
  Framing into 255-byte sub-blocks is the caller's responsibility. }
unit MediaKit.GIF.LZW;

{$DEFINE FPC_DELPHI_MODE}
{$I ..\dep\Z.Define.inc}
{$POINTERMATH ON}

interface

uses
  SysUtils, Z.Core, MediaKit.GIF.Types;

{ Encode palette indices into a GIF LZW byte stream. AMinCodeSize is 2..8
  (values outside are clamped); every byte of AIndices must be smaller than
  1 shl AMinCodeSize or EGIFError is raised. An empty input still produces
  a valid Clear + EOI stream. }
function GIFLZWEncode(const AIndices: TBytes; AMinCodeSize: Integer): TBytes;

{ Decode a GIF LZW byte stream. AExpectedCount is a capacity hint (number of
  pixels expected for the frame). AIndices receives the decoded indices and
  its length is the actual number of decoded pixels. Raises EGIFError on an
  invalid code or a corrupt stream. }
procedure GIFLZWDecode(const AData: TBytes; AOffset, ACount, AMinCodeSize,
  AExpectedCount: Integer; out AIndices: TBytes);

implementation

const
  LZWClearCodeBase = 0;
  LZWMaxCode = 4095;

function GIFLZWEncode(const AIndices: TBytes; AMinCodeSize: Integer): TBytes;
const
  HashSize = 8192;
  HashMask = HashSize - 1;
var
  minCodeSize, clearCode, eoiCode, codeSize, nextCode: Integer;
  hashKey: array of LongWord;
  hashVal: array of Integer;
  outBuf: TBytes;
  outLen, outCap: Integer;
  bitBuf: LongWord;
  bitCount: Integer;
  curCode, c, found, i, count: Integer;
  key: LongWord;

  procedure EnsureOut(ANeed: Integer);
  var
    newCap: Integer;
  begin
    if outLen + ANeed <= outCap then
      Exit;
    newCap := outCap;
    if newCap < 256 then
      newCap := 256;
    while newCap < outLen + ANeed do
      Inc(newCap, newCap);
    SetLength(outBuf, newCap);
    outCap := newCap;
  end;

  procedure EmitByte(B: Byte);
  begin
    EnsureOut(1);
    outBuf[outLen] := B;
    Inc(outLen);
  end;

  procedure WriteCode(ACode, ABits: Integer);
  begin
    { bitCount is always < 8 here, so bitCount + ABits <= 19 fits a LongWord. }
    bitBuf := bitBuf or (LongWord(ACode) shl bitCount);
    Inc(bitCount, ABits);
    while bitCount >= 8 do
      begin
        EmitByte(Byte(bitBuf and $FF));
        bitBuf := bitBuf shr 8;
        Dec(bitCount, 8);
      end;
    { GIF "early change" rule: the decoder lags one dictionary entry behind
      the encoder, so the width increases only after the code following the
      one that filled the current width has been written. }
    if (nextCode > (1 shl codeSize) - 1) and (codeSize < 12) then
      Inc(codeSize);
  end;

  procedure FlushBits;
  begin
    if bitCount > 0 then
      begin
        EmitByte(Byte(bitBuf and $FF));
        bitBuf := 0;
        bitCount := 0;
      end;
  end;

  procedure ResetDict;
  begin
    FillChar(hashKey[0], HashSize * SizeOf(LongWord), $FF);
    nextCode := clearCode + 2;
    codeSize := minCodeSize + 1;
  end;

  function FindCode(AKey: LongWord): Integer;
  var
    h: LongWord;
  begin
    h := ((AKey * 37) xor (AKey shr 7)) and HashMask;
    while hashKey[h] <> $FFFFFFFF do
      begin
        if hashKey[h] = AKey then
          begin
            Result := hashVal[h];
            Exit;
          end;
        h := (h + 1) and HashMask;
      end;
    Result := -1;
  end;

  procedure InsertCode(AKey: LongWord; ACode: Integer);
  var
    h: LongWord;
  begin
    h := ((AKey * 37) xor (AKey shr 7)) and HashMask;
    while hashKey[h] <> $FFFFFFFF do
      h := (h + 1) and HashMask;
    hashKey[h] := AKey;
    hashVal[h] := ACode;
  end;

begin
  minCodeSize := AMinCodeSize;
  if minCodeSize < 2 then
    minCodeSize := 2;
  if minCodeSize > 8 then
    minCodeSize := 8;

  clearCode := 1 shl minCodeSize;
  eoiCode := clearCode + 1;

  SetLength(hashKey, HashSize);
  SetLength(hashVal, HashSize);
  outLen := 0;
  outCap := 0;
  bitBuf := 0;
  bitCount := 0;

  ResetDict;
  WriteCode(clearCode, codeSize);

  count := Length(AIndices);
  if count > 0 then
    begin
      curCode := AIndices[0];
      if curCode >= clearCode then
        raise EGIFError.CreateFmt('GIF LZW encode: index %d exceeds palette (min code size %d)',
          [curCode, minCodeSize]);
      i := 1;
      while i < count do
        begin
          c := AIndices[i];
          if c >= clearCode then
            raise EGIFError.CreateFmt('GIF LZW encode: index %d exceeds palette (min code size %d)',
              [c, minCodeSize]);
          key := (LongWord(curCode) shl 8) or LongWord(c);
          found := FindCode(key);
          if found >= 0 then
            begin
              curCode := found;
            end
          else
            begin
              WriteCode(curCode, codeSize);
              if nextCode < GIFMaxCodeCount then
                begin
                  InsertCode(key, nextCode);
                  Inc(nextCode);
                end
              else
                begin
                  { Dictionary is full: signal a clear at the current width,
                    then restart the code table from scratch. }
                  WriteCode(clearCode, codeSize);
                  ResetDict;
                end;
              curCode := c;
            end;
          Inc(i);
        end;
      WriteCode(curCode, codeSize);
    end;
  WriteCode(eoiCode, codeSize);
  FlushBits;

  SetLength(outBuf, outLen);
  Result := outBuf;
end;

procedure GIFLZWDecode(const AData: TBytes; AOffset, ACount, AMinCodeSize,
  AExpectedCount: Integer; out AIndices: TBytes);
var
  minCodeSize, clearCode, eoiCode, codeSize, nextCode: Integer;
  prefix: array [0 .. LZWMaxCode] of Integer;
  suffix: array [0 .. LZWMaxCode] of Byte;
  firstOf: array [0 .. LZWMaxCode] of Byte;
  stack: array [0 .. LZWMaxCode] of Byte;
  outLen, outCap: Integer;
  bitBuf: LongWord;
  bitCount, bytePos: Integer;
  oldCode, code, sp, t, fc, i: Integer;

  function FetchCode(ABits: Integer): Integer;
  begin
    while bitCount < ABits do
      begin
        if bytePos >= ACount then
          begin
            Result := -1;
            Exit;
          end;
        bitBuf := bitBuf or (LongWord(AData[AOffset + bytePos]) shl bitCount);
        Inc(bytePos);
        Inc(bitCount, 8);
      end;
    Result := Integer(bitBuf and ((LongWord(1) shl ABits) - 1));
    bitBuf := bitBuf shr ABits;
    Dec(bitCount, ABits);
  end;

  procedure Emit(B: Byte);
  begin
    if outLen >= outCap then
      begin
        if outCap < 256 then
          outCap := 256
        else
          Inc(outCap, outCap);
        SetLength(AIndices, outCap);
      end;
    AIndices[outLen] := B;
    Inc(outLen);
  end;

  procedure AddEntry(AOld, ASuffix: Integer);
  begin
    if nextCode >= GIFMaxCodeCount then
      Exit;
    prefix[nextCode] := AOld;
    suffix[nextCode] := Byte(ASuffix);
    if AOld < clearCode then
      firstOf[nextCode] := Byte(AOld)
    else
      firstOf[nextCode] := firstOf[AOld];
    Inc(nextCode);
    if (nextCode = (1 shl codeSize)) and (codeSize < 12) then
      Inc(codeSize);
  end;

  procedure EmitChain(AStart: Integer);
  var
    p, n: Integer;
  begin
    p := AStart;
    n := 0;
    while p >= clearCode do
      begin
        if n > LZWMaxCode then
          raise EGIFError.Create('GIF LZW decode: dictionary chain loop');
        stack[n] := suffix[p];
        Inc(n);
        p := prefix[p];
      end;
    stack[n] := Byte(p);
    Inc(n);
    while n > 0 do
      begin
        Dec(n);
        Emit(stack[n]);
      end;
  end;

begin
  if (AOffset < 0) or (ACount < 0) or (AOffset + ACount > Length(AData)) then
    raise EGIFError.Create('GIF LZW decode: data range out of bounds');
  minCodeSize := AMinCodeSize;
  if (minCodeSize < 1) or (minCodeSize > 11) then
    raise EGIFError.CreateFmt('GIF LZW decode: invalid min code size %d', [minCodeSize]);

  clearCode := 1 shl minCodeSize;
  eoiCode := clearCode + 1;
  for i := 0 to clearCode - 1 do
    firstOf[i] := Byte(i);
  for i := 0 to LZWMaxCode do
    begin
      prefix[i] := 0;
      suffix[i] := 0;
    end;

  outLen := 0;
  outCap := AExpectedCount;
  if outCap < 256 then
    outCap := 256;
  SetLength(AIndices, outCap);

  bitBuf := 0;
  bitCount := 0;
  bytePos := 0;

  codeSize := minCodeSize + 1;
  nextCode := eoiCode + 1;
  oldCode := -1;

  while True do
    begin
      code := FetchCode(codeSize);
      if code < 0 then
        { End of bytes. Valid GIFs end with EOI, but be tolerant of streams
          that stop right after the last pixel. }
        Break;
      if code = clearCode then
        begin
          codeSize := minCodeSize + 1;
          nextCode := eoiCode + 1;
          oldCode := -1;
          Continue;
        end;
      if code = eoiCode then
        Break;
      if oldCode < 0 then
        begin
          if code >= clearCode then
            raise EGIFError.CreateFmt('GIF LZW decode: first code %d is not a literal',
              [code]);
          Emit(Byte(code));
          oldCode := code;
          Continue;
        end;
      if code < nextCode then
        begin
          if code >= clearCode then
            fc := firstOf[code]
          else
            fc := Byte(code);
          EmitChain(code);
          AddEntry(oldCode, fc);
          oldCode := code;
        end
      else if code = nextCode then
        begin
          { KwKwK case: the code refers to the entry that is about to be
            created, equal to previous string + its first character. }
          if oldCode < clearCode then
            fc := oldCode
          else
            fc := firstOf[oldCode];
          EmitChain(oldCode);
          Emit(Byte(fc));
          AddEntry(oldCode, fc);
          oldCode := code;
        end
      else
        raise EGIFError.CreateFmt('GIF LZW decode: invalid code %d (next free %d)',
          [code, nextCode]);
    end;

  SetLength(AIndices, outLen);
end;

end.