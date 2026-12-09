import { describe, test } from '@e2e-dev/web';
import { expect } from 'e2e';

import { FIXTURE_PULL_PATH } from '../github/fixture.ts';

const changedFile = `${FIXTURE_PULL_PATH}?file=src/container/WidgetContainer.js`;

describe('search', { platforms: ['web'] }, () => {
  test('searches the repository for the selected text', async ({ app, browser, screen }) => {
    await app.open(changedFile);
    await expect(screen.getByRole('group', 'Added line 27')).toContainText('getStores(props, context)');
    await browser.evaluate(() => {
      const row = document.querySelector('[aria-label="Added line 27"]');
      if (!row) throw new Error('No line 27');
      const walker = document.createTreeWalker(row, NodeFilter.SHOW_TEXT);
      for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        const at = node.textContent?.indexOf('getStores') ?? -1;
        if (at < 0) continue;
        const range = document.createRange();
        range.setStart(node, at);
        range.setEnd(node, at + 'getStores'.length);
        getSelection()?.removeAllRanges();
        getSelection()?.addRange(range);
        return;
      }
      throw new Error('No getStores on line 27');
    });

    await browser.keyboard.press('Control+Shift+F');

    await expect(screen.getByLabel('Search in repository')).toHaveValue('getStores');
    await expect(screen.getByRole('region', 'Search')).toContainText('14 results in 4 files');
    await expect(screen.getByRole('treeitem', 'src/utils/WidgetUtils.js, 4 results')).toBeVisible();
  });

  test('opens a result in a file the pull request did not change', async ({ app, browser, screen }) => {
    await app.open(changedFile);
    await expect(screen.getByRole('group', 'Line 13')).toBeVisible();
    await browser.keyboard.press('Control+Shift+F');
    await screen.getByLabel('Search in repository').fill('getStores');
    await expect(screen.getByRole('region', 'Search')).toContainText('14 results in 4 files');
    await screen.getByRole('button', 'Collapse all').tap();
    await screen.getByRole('treeitem', 'docs/Widget-Utils.md, 2 results').tap();

    await screen.getByRole('treeitem', 'Line 12').tap();

    await expect(screen.getByText('Not changed in this pull request')).toBeVisible();
    await expect(screen.getByRole('search', 'Find in file')).toContainText('2 of 2');
  });

  test('finds text within the open file', async ({ app, browser, screen }) => {
    await app.open(changedFile);
    await expect(screen.getByRole('group', 'Line 13')).toBeVisible();

    await browser.keyboard.press('Control+F');
    await screen.getByRole('textbox', 'Find in file').fill('getStores');

    // 7 in the new file, plus the removed version of line 27.
    await expect(screen.getByRole('search', 'Find in file')).toContainText('of 8');
  });

  test('focuses the find input on Control+F so the next keystrokes type into it', async ({ app, browser, screen }) => {
    await app.open(changedFile);
    await screen.getByRole('group', 'Line 13').waitFor();

    await browser.keyboard.press('Control+F');
    await browser.keyboard.type('getStores');

    const input = screen.getByRole('textbox', 'Find in file');
    await expect(input).toBeFocused();
    await expect(input).toHaveValue('getStores');
    await expect(screen.getByRole('search', 'Find in file')).toContainText('of 8');
  });
});
