# 공시지가기준법 검산 독립 대조 — 가상 필지 (2026-12-06)

상태: `CHAT_IMPLEMENTATION_COMPLETE / LOCAL_GATE_PENDING` · 원본 코드 수정 없음(최초 결과 기록본)

## 1. 기준과 입력

- 대상 코드: 저장소 `main` HEAD `30291f4`에서 `node scripts/build_release_v1.js`로 빌드한 `dist/release-v1` (`Release v1 · 1.0.0-rc.4`). `RUN_BSO.cmd` → `scripts/run_bso_v1.ps1` → `scripts/serve_product_v2.js dist/release-v1`와 같은 경로다.
- **ThinkPad `C:\Users\chohy\BSO-local\ai-studio-port-3817cbe`는 직접 실행하지 못했다.** 커밋 `3817cbe`는 원격 저장소의 어느 브랜치에도 없고, ThinkPad 폴더는 클라우드 세션에 제공되지 않았다. 이 결과가 해당 포트에도 같은지는 로컬 게이트로 남긴다.
- 입력 종류: **직접 작성한 합성 예시 JSON**. Google AI Studio 실제 응답이 아니다. 실제 사건자료, 유료 API, VWorld 호출은 사용하지 않았다.
- 기존 TEST-A / 101은 사용하지 않았다. 가상 필지는 `가상시 시험동 201 (합성)`, 사건명은 `VIRTUAL-CALC-A/B`다.
- 투입 경로: 홈 **사건 불러오기** (`bso-case-backup/1.0`)

| 파일 | 내용 |
|---|---|
| `virtual_calc_A.json` | 원문에 요인과 결정단가만 있음. 산출단가와 평가금액은 비어 있음. 단가 결정 사유 없음 |
| `virtual_calc_B.json` | A에 산출단가 125,970과 평가금액 12,600,000 기재를 추가함. 단가 결정 사유 없음 |

공통 조건: 공시지가 100,000원/㎡, 시점수정 1.02, 지역요인 1.00, 개별요인 0.95, 그 밖의 요인 1.30, 결정단가 126,000원/㎡, 면적 100㎡

## 2. 독립 계산 (BSO와 별도)

- 산출단가 = 100,000 × 1.02 × 1.00 × 0.95 × 1.30 = **125,970원/㎡**
- 결정단가와의 차이 = 126,000 − 125,970 = **+30원/㎡** (+0.0238%)
- 결정단가 기준 평가금액 = 126,000 × 100 = **12,600,000원** (참고: 산출단가 기준 금액은 12,597,000원, 차이 3,000원)
- 결정단가 126,000원은 산출단가를 천원 단위로 반올림한 값과 같다. 하지만 원문에 결정 사유가 없으므로 반올림으로 결정했다고 **추정할 수 있을 뿐 확인된 것은 아니다**.

## 3. 대조 결과 (평가검토 → 필지별 평가결과)

| 항목 | 독립 계산값 | BSO 표시값 A | BSO 표시값 B | 판정 |
|---|---|---|---|---|
| 산출단가 | 125,970 | `—` | 125,970 | A: BSO가 계산하지 않음(입력값을 그대로 표시). B: 일치. 단, 입력값을 그대로 옮긴 값이고 검산한 값이 아님 |
| 결정단가와의 차이 | +30 (0.024%) | 열 없음 | 열 없음 | **표시 기능 없음**. 쟁점 기준은 \|차이\| > max(1,000, 산출단가×1%)이며, 이 사례는 1,259.7보다 작아 쟁점 후보를 만들지 않음 |
| 평가금액 | 12,600,000 | `—` + "평가결과 누락" HIGH | 12,600,000 | A: 금액을 만들지 않고 누락으로 보류함(값 생성 금지 원칙대로 동작). B: 일치(입력값 그대로 표시) |
| 반올림 단정 | 하면 안 됨 | 없음 | 없음 | **적합**. 화면·쟁점·결과물 화면에 반올림·단수 문구 없음 |
| 지역요인 1.00 | — | 표에 열 없음(원문·수정 패널에는 1) | 같음 | 표시 누락(이번 값 1.00은 결과에 영향 없음) |

## 4. 불일치·관찰 (수정 전 최초 기록)

1. **BSO는 공시지가기준법 산식을 재계산하지 않는다.** `browser/product-v2/` 어디에도 `official_price × time_correction × …` 또는 `area × unit_price` 계산이 없다. 원문에서 산출단가를 잘못 읽어도(예: 126,000) 요인 곱과 어긋난다는 점을 잡지 못한다.
   - `browser/product-v2/app.js:91` 평가결과 표 열 정의 (지역요인 열 없음, 차이 열 없음)
   - `browser/product-v2/issue-engine.js:107-117` `APPLIED_CALCULATED_PRICE_GAP` (적용단가와 산출단가만 비교, 임계 max(1,000원, 1%))
2. **차이 미표시**: 30원 차이는 화면 어디에도 나타나지 않는다.
3. **지역요인 열 누락**: `app.js:91`의 표에 지역요인 열이 없다. 값은 `record-inspector.js:20` 편집 패널에만 보인다.
4. **누락 문구가 부정확함 (A)**: 적용단가 126,000은 연결되어 있는데도 "적용단가·평가금액이 연결되지 않았습니다"라고 표시한다. 빠진 값은 금액뿐이다.
   - `browser/product-v2/issue-engine.js:84`, `browser/product-v2/appraisal-coverage.js:5` (`unit_price`와 `amount`를 모두 필수로 요구)
5. 파서 주석 `parser/src/scan/scan_case_adapter.js:19-20`은 "산출단가는 적용단가를 반올림하기 직전 값"이라고 전제한다(허용오차 2%). 화면에 단정 문구로 노출되지는 않지만 내부 가정으로 남아 있다.
6. 운영 주의: **사건 불러오기는 세션의 사건 목록 전체를 백업 내용으로 교체한다** (`browser/product-v2/case-registry.js` `importBundle` → `this.entries=entries`). ThinkPad에서 이 자료를 넣기 전에 TEST-A 사건을 먼저 **사건 저장**으로 보관해야 한다.

## 5. 재현 경로

```bash
npm ci
node scripts/build_release_v1.js
node scripts/serve_product_v2.js dist/release-v1 4174   # 또는 RUN_BSO.cmd
# 다른 창에서
node docs/review/calc_crosscheck_20261206/replay.js      # BSO_URL, BSO_CHROMIUM(선택)
```

수동 재현: 홈 → 사건 불러오기 → `virtual_calc_A.json` 또는 `virtual_calc_B.json` → 03 평가검토 → 필지별 평가결과 → 06 쟁점·결과물

`valuation_A_initial.png`와 `valuation_B_initial.png`는 최초 실행 화면이다. 콘솔 오류는 B에서 0건이고, A의 일부 실행에서 404 리소스 1건이 있었다(계산 표시와 무관).

## 6. 남은 로컬 게이트

- ThinkPad `ai-studio-port-3817cbe`에서 `RUN_BSO.cmd`로 위 두 JSON을 넣어 같은 결과가 나오는지 확인한다. 그 포트에 AI Studio 전용 가져오기 화면이 따로 있으면 그 화면에서도 확인한다.
