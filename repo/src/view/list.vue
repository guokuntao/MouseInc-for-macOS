<template>
  <div class="gesture-list-page fade-in">
    <!-- Tips Alert -->
    <div class="alerts-section">
    <el-alert type="info" :closable="false" class="modern-alert" show-icon>
      <template #title>
        <div class="alert-content">
          <span>{{ $t('list_tips1') }}</span>
          <router-link to="settings">
            <el-link type="primary">{{ $t('list_tips2') }}</el-link>
          </router-link>
          <span>{{ $t('list_tips3') }}</span>
        </div>
      </template>
    </el-alert>
    </div>

    <!-- Gesture Grid -->
    <div class="gesture-grid" v-if="cfg.Gestures && cfg.Gestures.length > 0">
      <div
        v-for="(info, i) in cfg.Gestures"
        :key="info.Sign"
        class="gesture-card"
        :class="{ 'is-dragging': draggingIndex === i }"
        @mouseenter="hoverIndex = i"
        @mouseleave="hoverIndex = -1"
      >
        <div class="card-visual">
          <div class="gesture-preview">
            <el-image :src="imgsrc(info)" fit="contain" class="gesture-image" lazy />
          </div>
        </div>

        <div class="card-content">
          <el-input
            v-model="info.Sign"
            size="small"
            @change="(val) => change(info, val)"
            class="pattern-input"
          />
          <div class="action-summary" :title="actionSummary(info.Sign)">
            {{ actionSummary(info.Sign) || $t('no_actions') }}
          </div>
        </div>

        <div class="card-actions" :class="{ visible: hoverIndex === i }">
          <el-button
            type="primary"
            :icon="Edit"
            circle
            size="small"
            :title="$t('actions')"
            @click="openEditor(info)"
          />
          <el-button
            type="danger"
            :icon="Delete"
            circle
            size="small"
            @click="confirmDelete(info)"
          />
        </div>
      </div>
    </div>

    <!-- Empty State -->
    <div v-else class="empty-state">
      <h3>{{ $t('no_gestures') }}</h3>
      <p>{{ $t('no_gestures_desc') }}</p>
      <el-button type="primary" @click="$router.push('settings')">
        {{ $t('enable_gesture') }}
      </el-button>
    </div>

    <!-- Delete Confirmation Dialog -->
    <el-dialog
      v-model="deleteDialog.visible"
      width="400px"
      align-center
      :show-close="false"
      class="modern-dialog"
    >
      <template #header>
        <div class="dialog-header-danger">
          <span>{{ $t('confirm_delete') }}</span>
        </div>
      </template>

      <div class="dialog-body">
        <p class="delete-text">
          {{ $t('delete_gesture_confirm', { pattern: deleteDialog.pattern }) }}
        </p>
      </div>

      <template #footer>
        <div class="dialog-footer">
          <el-button @click="deleteDialog.visible = false">
            {{ $t('cancel') }}
          </el-button>
          <el-button type="danger" @click="executeDelete">
            {{ $t('delete') }}
          </el-button>
        </div>
      </template>
    </el-dialog>

    <!-- Action Editor -->
    <el-dialog
      v-model="actionDialog.editing"
      :title="actionDialog.title"
      width="720px"
      align-center
      destroy-on-close
      class="modern-dialog"
      :close-on-click-modal="false"
    >
      <div class="dialog-body">
        <el-form label-position="top" @submit.prevent>
          <div class="form-row">
            <el-form-item :label="$t('sign')" class="form-item-half">
              <el-input v-model="actionDialog.sign" size="large" placeholder="UP-DOWN" />
            </el-form-item>
            <el-form-item :label="$t('name')" class="form-item-half">
              <el-input v-model="actionDialog.name" size="large" :placeholder="$t('enter_name')" />
            </el-form-item>
          </div>

          <el-form-item :label="$t('valid')" class="form-item-half">
            <el-switch v-model="actionDialog.valid" />
          </el-form-item>

          <el-form-item :label="$t('actions')" class="full-width-item">
            <div class="json-editor-wrapper">
              <JsonEdit
                :value="actionDialog.actions"
                :editing="actionDialog.editing"
                @on-input="actionDialog.newActions = $event"
              />
            </div>
          </el-form-item>
        </el-form>
      </div>

      <template #footer>
        <div class="dialog-footer">
          <el-button size="large" @click="actionDialog.editing = false">
            {{ $t('cancel') }}
          </el-button>
          <el-button type="primary" size="large" class="save-btn" @click="saveActions">
            {{ $t('ok') }}
          </el-button>
        </div>
      </template>
    </el-dialog>
  </div>
</template>

<script setup lang="ts">
import { computed, reactive, ref } from 'vue'
import { useStore } from 'vuex'
import { useI18n } from 'vue-i18n'
import { Delete, Edit } from '@element-plus/icons-vue'
import JsonEdit from './components/json.vue'
import type { Config } from '@/types/index.ts'

interface GestureInfo {
  Sign: string
  [key: string]: unknown
}

interface DeleteDialog {
  visible: boolean
  info: GestureInfo | null
  pattern: string
}

interface MatchRow {
  Valid: boolean
  Sign: string
  Name: string
  Actions: string[][]
}

interface ActionDialog {
  editing: boolean
  title: string
  info: GestureInfo | null
  sign: string
  name: string
  valid: boolean
  actions: string[][]
  newActions: string[][]
}

const store = useStore()
const { t: $t } = useI18n()
const cfg = computed<Config>(() => store.getters.cfg)
const gestures = computed<Record<string, string>>(() => store.getters.gestures)

const hoverIndex = ref(-1)
const draggingIndex = ref(-1)
const deleteDialog = ref<DeleteDialog>({
  visible: false,
  info: null,
  pattern: ''
})
const actionDialog = reactive<ActionDialog>({
  editing: false,
  title: '',
  info: null,
  sign: '',
  name: '',
  valid: true,
  actions: [],
  newActions: []
})

function matchRows (): MatchRow[] {
  return (cfg.value as unknown as { MatchGlobal?: MatchRow[] }).MatchGlobal || []
}

function findMatchRow (sign: string): MatchRow | undefined {
  const upper = sign.toUpperCase()
  return matchRows().find(row => (row.Sign || '').toUpperCase() === upper)
}

function formatActions (actions: string[][] | undefined): string {
  if (!Array.isArray(actions) || actions.length === 0) return ''
  return actions.map(item => Array.isArray(item) ? item.join(' ') : String(item)).join(' → ')
}

function actionSummary (sign: string): string {
  return formatActions(findMatchRow(sign)?.Actions)
}

function imgsrc (info: GestureInfo): string {
  return gestures.value[info.Sign] ? gestures.value[info.Sign] : gestures.value['placeholder']
}

function change (info: GestureInfo, value: string) {
  // 不能用 toUpperCase：`h` 这类小写形状手势转成 `H` 后就和 Gestures 里的模板对不上了
  const target = String(value || '').trim()
  const old = info.Sign
  if (!target || target.toUpperCase() === old.toUpperCase()) return
  gestures.value[target] = gestures.value[old]
  if (target !== old) delete gestures.value[old]
  info.Sign = target
  const row = findMatchRow(old)
  if (row) row.Sign = target
}

function openEditor (info: GestureInfo) {
  const row = findMatchRow(info.Sign)
  actionDialog.info = info
  actionDialog.title = `${info.Sign} · ${$t('actions')}`
  actionDialog.sign = info.Sign
  actionDialog.name = row?.Name || ''
  actionDialog.valid = row?.Valid ?? true
  actionDialog.actions = row?.Actions ? JSON.parse(JSON.stringify(row.Actions)) : []
  actionDialog.newActions = actionDialog.actions
  actionDialog.editing = true
}

function saveActions () {
  const info = actionDialog.info
  // 保留原始大小写（形状手势 h 区分大小写）
  const sign = actionDialog.sign.trim()
  if (!info || !sign) return

  change(info, sign)

  const root = cfg.value as unknown as { MatchGlobal?: MatchRow[] }
  if (!Array.isArray(root.MatchGlobal)) root.MatchGlobal = []
  let row = findMatchRow(sign)
  if (!row) {
    row = { Valid: true, Sign: sign, Name: '', Actions: [] }
    root.MatchGlobal.push(row)
  }
  row.Sign = sign
  row.Name = actionDialog.name
  row.Valid = actionDialog.valid
  row.Actions = actionDialog.newActions || []
  actionDialog.editing = false
}

function confirmDelete (info: GestureInfo) {
  deleteDialog.value.info = info
  deleteDialog.value.pattern = info.Sign
  deleteDialog.value.visible = true
}

function executeDelete () {
  const info = deleteDialog.value.info
  if (info) {
    delete gestures.value[info.Sign]
    const index = cfg.value.Gestures?.findIndex((item: unknown) => (item as GestureInfo).Sign === info.Sign)
    if (index !== undefined && index !== -1) {
      cfg.value.Gestures?.splice(index, 1)
    }
    const root = cfg.value as unknown as { MatchGlobal?: MatchRow[] }
    if (Array.isArray(root.MatchGlobal)) {
      root.MatchGlobal = root.MatchGlobal.filter(row => (row.Sign || '').toUpperCase() !== info.Sign.toUpperCase())
    }
    deleteDialog.value.visible = false
  }
}
</script>

<style lang="less" scoped>
.gesture-list-page {
  &:extend(.page-container);
}

.action-summary {
  margin-top: 6px;
  font-size: 12px;
  line-height: 16px;
  color: var(--text-secondary);
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.card-actions {
  gap: 6px;
}

.form-row {
  display: flex;
  gap: 16px;
}

.form-item-half {
  flex: 1;
  min-width: 0;
}

.full-width-item,
.json-editor-wrapper {
  width: 100%;
}

.empty-state {
  text-align: center;
  padding: 80px 20px;
  background: var(--bg-card);
  border: 1px solid var(--border-color);
  border-radius: var(--radius-lg);

  h3 {
    margin: 0 0 8px;
    font-size: 18px;
    color: var(--text-primary);
  }

  p {
    margin: 0 0 24px;
    font-size: 14px;
    color: var(--text-secondary);
  }
}
</style>
