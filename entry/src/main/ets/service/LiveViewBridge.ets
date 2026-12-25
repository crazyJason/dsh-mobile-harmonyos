/**
 * Optional HarmonyOS Live View (实况窗) bridge for live task progress.
 *
 * Live View Kit requires the PROGRESS scenario permission from Huawei; community builds may not
 * hold it. Every call is capability-guarded and fails closed to the ordinary notification path.
 */
import { liveViewManager } from '@kit.LiveViewKit';
import { wantAgent } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Log } from '../common/Log';
import { TaskCounts } from '../protocol/TaskProgress';
import { AppService } from './AppService';

const LIVE_VIEW_ID: number = 0x0D5B02;
let disabled: boolean = false;
let started: boolean = false;
let sequence: number = 0;
let tapAgent: object | undefined = undefined;

async function getTapAgent(): Promise<object | undefined> {
  if (tapAgent !== undefined) {
    return tapAgent;
  }
  try {
    const info: wantAgent.WantAgentInfo = {
      wants: [{ bundleName: 'io.github.crazyjason.dshmobile.hmos', abilityName: 'EntryAbility' }],
      requestCode: LIVE_VIEW_ID,
      actionType: wantAgent.OperationType.START_ABILITIES,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    };
    tapAgent = await wantAgent.getWantAgent(info);
  } catch (error) {
    Log.warn('live view tap agent unavailable');
  }
  return tapAgent;
}

export async function updateTaskLiveView(counts: TaskCounts, title: string): Promise<void> {
  if (disabled || !canIUse('SystemCapability.LiveView.LiveViewService')) {
    return;
  }
  try {
    const enabled: boolean = await liveViewManager.isLiveViewEnabled();
    if (!enabled) {
      disabled = true;
      Log.warn('live view switch is disabled');
      return;
    }
    const capsule: liveViewManager.TextCapsule = {
      type: liveViewManager.CapsuleType.CAPSULE_TYPE_TEXT,
      status: counts.active() ? 1 : -1,
      title: `DSH ${counts.running + counts.waiting}`,
      content: title.substring(0, 24),
      icon: 'live_view_icon.png',
      backgroundColor: '#FF141B28',
      isContentDisplayed: true,
      tailIcon: 'live_view_icon.png',
      isTailIconDisplayed: false
    };
    const view: liveViewManager.LiveView = {
      id: LIVE_VIEW_ID,
      event: 'PROGRESS',
      sequence: ++sequence,
      isMute: true,
      liveViewData: {
        primary: {
          title: AppService.tr('task_title'),
          content: [{ text: AppService.trFormat('task_summary', String(counts.running),
            String(counts.waiting), String(counts.failed)) + ' · ' +
            AppService.trFormat('task_completed_label', String(counts.completed)) }],
          clickAction: await getTapAgent(),
          layoutData: {
            layoutType: liveViewManager.LayoutType.LAYOUT_TYPE_PROGRESS,
            progress: counts.total > 0 ? Math.round((counts.completed * 100) / counts.total) : 0,
            nodeIcons: ['live_view_icon.png', 'live_view_icon.png']
          }
        },
        capsule: capsule
      }
    };
    if (counts.active()) {
      if (started) {
        await liveViewManager.updateLiveView(view);
      } else {
        await liveViewManager.startLiveView(view);
        started = true;
      }
    } else if (started) {
      await liveViewManager.stopLiveView(view);
      started = false;
    }
  } catch (error) {
    disabled = true;
    const err: BusinessError = error as BusinessError;
    Log.warn(`live view unavailable: ${err.code} ${err.message}`);
  }
}

export function clearTaskLiveView(): void {
  if (disabled || !started || !canIUse('SystemCapability.LiveView.LiveViewService')) {
    return;
  }
  const view: liveViewManager.LiveView = {
    id: LIVE_VIEW_ID,
    event: 'PROGRESS',
    sequence: ++sequence,
    liveViewData: {
      primary: {
        title: AppService.tr('task_title'),
        content: [{ text: AppService.tr('task_live_ended') }],
        clickAction: tapAgent,
        layoutData: { layoutType: liveViewManager.LayoutType.LAYOUT_TYPE_PROGRESS, progress: 100, nodeIcons: ['live_view_icon.png', 'live_view_icon.png'] }
      },
      capsule: {
        type: liveViewManager.CapsuleType.CAPSULE_TYPE_TEXT,
        status: -1,
        title: 'DSH',
        content: AppService.tr('task_live_ended'),
        icon: 'live_view_icon.png', backgroundColor: '#FF141B28', isContentDisplayed: true,
        tailIcon: 'live_view_icon.png', isTailIconDisplayed: false
      }
    }
  };
  started = false;
  liveViewManager.stopLiveView(view).catch((error: BusinessError) => {
    Log.warn(`live view stop failed: ${error.code}`);
  });
}
