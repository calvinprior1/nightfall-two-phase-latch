import asyncio, base64, json, os, sys
from playwright.async_api import async_playwright
OUT = '/home/claude/work/retro/src_glb'
os.makedirs(OUT, exist_ok=True)
async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch(executable_path='/usr/bin/google-chrome', args=['--no-sandbox','--use-angle=swiftshader','--enable-unsafe-swiftshader','--ignore-gpu-blocklist'])
        pg = await b.new_page(viewport={'width': 800, 'height': 500})
        logs = []
        pg.on('console', lambda m: logs.append(m.type + ': ' + m.text) if m.type in ('error', 'warning') else None)
        pg.on('pageerror', lambda e: logs.append('PAGEERROR: ' + str(e)))
        await pg.goto('http://127.0.0.1:8765/export.html')
        await pg.wait_for_function('window.__ready===true', timeout=120000)
        res = await pg.evaluate('window.exportAll()')
        for k in ('room', 'tv'):
            data = base64.b64decode(res[k])
            open(f'{OUT}/{k}.glb', 'wb').write(data)
            print(k, len(data))
        open(f'{OUT}/meta.json', 'w').write(res['meta'])
        for l in logs[:30]:
            if 'GPU stall' in l: continue
            print(l)
        await b.close()
asyncio.run(main())
