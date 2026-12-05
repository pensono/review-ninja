import { describe, test } from '@e2e-dev/web';
import { expect } from 'e2e';

import { FIXTURE_PULL_PATH } from '../github/fixture.ts';

describe('file diff', { platforms: ['web'] }, () => {
  test('shows the whole file with its changes marked', async ({ app, agent, screen }) => {
    await app.open(FIXTURE_PULL_PATH);

    await agent.act('open the changed file {file}', { params: { file: 'WidgetContainer.js' } });

    // Line 13 is outside the lines GitHub's patch covers.
    await expect(screen.getByRole('group', 'Line 13')).toContainText('// Build the container class.');
    await expect(screen.getByRole('group', 'Removed line 27')).toContainText(
      'this._subscriptions.setStores(getStores(props));',
    );
    await expect(screen.getByRole('group', 'Added line 27')).toContainText(
      'this._subscriptions.setStores(getStores(props, context));',
    );
  });
});
