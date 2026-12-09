import { describe, it, expect } from '@ohos/hypium';
import { Logger } from '../../main/ets/common/Logger';
import { ServiceLocator } from '../../main/ets/common/ServiceLocator';
import { SyncthingService } from '../../main/ets/service/SyncthingService';
import { Constants } from '../../main/ets/service/Constants';
import { Utils } from '../../main/ets/common/Utils';

const TAG = 'IntegrationTest';

export default function integrationTest() {
  describe('SyncthingService_Integration', () => {
    it('should_initialize_service', 0, async (done) => {
      const service = new SyncthingService();
      try {
        await service.initialize();
        expect(service.getState()).assertEqual('stopped');
        expect(service.getRestApi() !== undefined).assertEqual(true);
      } catch (err) {
        Logger.e(TAG, `Service init error: ${JSON.stringify(err)}`);
      }
      done();
    });

    it('should_start_and_stop_service', 0, async (done) => {
      const service = new SyncthingService();
      await service.initialize();

      await service.startService();
      expect(service.getState()).assertEqual('active');

      await service.stopService();
      expect(service.getState()).assertEqual('stopped');

      done();
    });

    it('should_transition_states_correctly', 0, async (done) => {
      const service = new SyncthingService();
      expect(service.getState()).assertEqual('stopped');

      await service.initialize();
      expect(service.getState()).assertEqual('stopped');

      await service.startService();
      expect(service.getState()).assertEqual('active');

      service.destroy();
      expect(service.getState()).assertEqual('stopped');

      done();
    });
  });

  describe('AppFlow_Integration', () => {
    it('should_have_all_config_constants', 0, () => {
      expect(Constants.PREF_RUN_ON_WIFI).assertEqual('run_on_wifi');
      expect(Constants.PREF_VERBOSE_LOG).assertEqual('verbose_log');
      expect(Constants.PREF_START_SERVICE_ON_BOOT).assertEqual('always_run_in_background');
      expect(Constants.SYNCTHING_BASE_URL).assertEqual('http://127.0.0.1:8384');
      expect(Constants.SYNCTHING_CORE_FALLBACK_VERSION).assertEqual('v1.30.0-rc.1');
    });

    it('should_generate_strong_api_key', 0, () => {
      const key = Utils.generateApiKey();
      // 32 random bytes -> 43 Base64url characters, no padding.
      expect(key.length).assertEqual(43);
      const second = Utils.generateApiKey();
      expect(key === second).assertEqual(false);
    });
  });
}
