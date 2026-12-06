const { chromium } = require('playwright');
const path=require('path'),fs=require('fs');
(async()=>{
  const browser=await chromium.launch(process.env.BSO_CHROMIUM?{executablePath:process.env.BSO_CHROMIUM}:{}); const out={};
  for (const v of ['A','B']) {
    const page=await browser.newPage({viewport:{width:1440,height:1000},deviceScaleFactor:2});
    const errors=[]; page.on('pageerror',e=>errors.push(String(e))); page.on('console',m=>{if(m.type()==='error')errors.push(m.text())});
    await page.goto(process.env.BSO_URL||'http://127.0.0.1:4174/'); await page.waitForSelector('[data-case-import]');
    await page.setInputFiles('[data-case-import-input]', path.resolve(__dirname,`virtual_calc_${v}.json`));
    await page.waitForTimeout(800);
    const homeText=(await page.locator('body').innerText());
    await page.locator('[data-route="valuation"]').first().click(); await page.waitForTimeout(500);
    const table=page.locator('table').first();
    const headers=await table.locator('thead th').allInnerTexts();
    const cells=await table.locator('tbody tr').first().locator('td').allInnerTexts();
    const body=await page.locator('body').innerText();
    await page.screenshot({path:path.join(__dirname,"out_")+`valuation_${v}.png`,fullPage:true});
    // issues route
    const issueRoutes=await page.locator('[data-route]').evaluateAll(n=>n.map(x=>x.dataset.route+':'+x.innerText.replace(/\s+/g,' ')));
    const issues=await page.evaluate(()=>window.__bsoStore?.state?.issueCandidates||null);
    out[v]={headers,cells,errors,issueRoutes,issues,
      rounding_mentions:[...body.matchAll(/.{0,40}(반올림|단수|끝수|절사).{0,40}/g)].map(m=>m[0]),
      home_rounding:[...homeText.matchAll(/.{0,40}(반올림|단수|끝수|절사).{0,40}/g)].map(m=>m[0])};
    // inspect "원문·수정" for regional factor
    const edit=page.locator('tbody tr').first().locator('button').first();
    if (await edit.count()) { await edit.click(); await page.waitForTimeout(400); out[v].inspector=(await page.locator('body').innerText()).match(/지역요인[^\n]*\n?[^\n]*/g); await page.screenshot({path:path.join(__dirname,"out_")+`inspector_${v}.png`,fullPage:false}); }
    // issues page text
    for (const r of ['issues','review','output']) { const b=page.locator(`[data-route="${r}"]`); if(await b.count()){await page.keyboard.press('Escape').catch(()=>{});await b.first().click({force:true}).catch(()=>{});await page.waitForTimeout(300);const t=await page.locator('body').innerText();out[v]['route_'+r]=[...t.matchAll(/.{0,60}(산출단가|적용단가|반올림).{0,60}/g)].map(m=>m[0]);} }
    await page.close();
  }
  fs.writeFileSync(path.join(__dirname,"out_result.json"),JSON.stringify(out,null,2)); await browser.close();
})();
