import asyncio, json
from playwright.async_api import async_playwright
async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch(executable_path='/usr/bin/google-chrome', args=['--no-sandbox','--use-angle=swiftshader','--enable-unsafe-swiftshader','--ignore-gpu-blocklist'])
        pg = await b.new_page(viewport={'width': 800, 'height': 500})
        await pg.goto('http://127.0.0.1:8765/export_v.html')
        await pg.wait_for_function('window.__ready===true', timeout=180000)
        print(json.dumps(await pg.evaluate('window.padMatrix()')))
        await b.close()
asyncio.run(main())
