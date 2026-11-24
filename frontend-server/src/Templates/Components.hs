{- Copyright (C) 2025 Ilya Zamaratskikh

This program is free software; you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation; either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program; if not, see <http://www.gnu.org/licenses>. -}
{-# LANGUAGE QuasiQuotes #-}
module Templates.Components
  ( genericDeploymentForm
  , genericGroupActionFormData
  , genericGroupActionForm
  , genericInstanceActionFormData
  , genericInstanceActionForm
  , genericLargeSelectForm
  , unwrapErrorFunction
  , imageUsageModalForm
  , codemirrorField
  , genericPaginationWidget
  ) where

import           Api
import           Api.Keycloak.Models.Group
import           Data.Text                 (Text)
import qualified Data.Text                 as T
import           Jobservice.Models
import           Text.Blaze.Html
import           Text.Hamlet

genericPaginationWidget :: PagedResponse a -> Int -> (Int -> Html) -> Html
genericPaginationWidget r page pageF = let
  prevPages = (reverse . take 5 . reverse) [1..page-1]
  nextPages = countNextPages page r
  in [shamlet|
<nav .pagination.is-centered>
  <ul .pagination-list>
    $if page > 6
      <li>
        <a .pagination-link href=^{pageF 1}> 1
      <li>
        <span class="pagination-ellipsis">&hellip;</span>
    $if page /= 1
      $forall p <- prevPages
        <li>
          <a .pagination-link href=^{pageF p}> #{p}
    <li>
      <a .pagination-link.is-current> #{page}
    $forall p <- (take 5 nextPages)
      <li>
        <a .pagination-link href=^{pageF p}> #{p}
    $if length nextPages > 6
      <li>
        <span class="pagination-ellipsis">&hellip;</span>
      <li>
        <a .pagination-link href=^{pageF (last nextPages)}> #{last nextPages}
|]

unwrapErrorFunction :: Html
unwrapErrorFunction = [shamlet|
const unwrapError = (r, success, error) => {
  if (r.ok) {
    success()
  } else {
    r.json().then(resp => {
      if (resp.context) {
        if (resp.context.message) {
          error(resp.context.message)
          return
        }
      }
      error(resp.error)
    }).catch(err => { error(err) })
  }
}
|]

codemirrorField :: String -> Html
codemirrorField bindTo = let
  v = [("x-data", ""),("x-init", "const editor = CodeMirror.fromTextArea($el, {lineNumbers: true,tabSize: 4});editor.setValue(" <> bindTo <> ");editor.on('change', () => {" <> bindTo <> "=editor.getValue();});")]
  in [shamlet|<textarea *{v}>|]

genericInstanceActionFormData :: Html
genericInstanceActionFormData = [shamlet|
<script>
  ^{unwrapErrorFunction}
  document.addEventListener('alpine:init', () => {
    Alpine.data("instanceActionFormData", (instanceId) => ({
      instanceId: instanceId,
      action: "makesnap",
      snapname: "",
      mask: "",
      sendRequest() {
        if (this.action == "check") {
          let url = "/api/deployment/instances/" + instanceId + "/" + this.action
          fetch(url).then(r => {
            unwrapError(r, () => { this.addNotification("Отправлен запрос на проверку стенда") }, (e) => this.addNotification(e))
          }).catch(err => {
            this.addNotification("Ошибка: " + err)
            console.log(err);
          });
        }
        if (this.snapname.length > 0 && (this.action == "makesnap" || this.action == "delsnap" || this.action == "rollback")) {
          let url = "/api/deployment/instances/" + instanceId + "/snapshot?snapname=" + encodeURIComponent(this.snapname) + "&mask=" + encodeURIComponent(this.mask) + (this.action == "delsnap" ? "&delete" : "") + (this.action == "rollback" ? "&rollback" : "")
          fetch(url).then(r => {
            if (this.action == "makesnap") {
              unwrapError(r, () => { this.addNotification("Отправлен запрос на создание снапшота " + this.snapname) }, (e) => this.addNotification(e))
            } else if (this.action == "delsnap") {
              unwrapError(r, () => { this.addNotification("Отправлен запрос на удаление снапшота " + this.snapname) }, (e) => this.addNotification(e))
            } else {
              unwrapError(r, () => { this.addNotification("Отправлен запрос на откат до снапшота " + this.snapname) }, (e) => this.addNotification(e))
            }
          }).catch(err => {
            this.addNotification("Ошибка: " + err)
            console.log(err);
          });
        }
      }
    }))
  })
|]

genericGroupActionFormData :: Maybe FoundGroup -> Html
genericGroupActionFormData group = [shamlet|
<script>
  ^{unwrapErrorFunction}
  document.addEventListener('alpine:init', () => {
    Alpine.data("groupDeploymentFormData", (deploymentId) => ({
      deploymentId: deploymentId,
      action: "deploy",
      group: "#{preEscapedToMarkup defaultGroup}",
      snapname: "",
      mask: "",
      force: false,
      sendRequest() {
        if (this.action == "check") {
          let url = "/api/deployment/deployments/" + deploymentId + "/" + this.action + "/group?group=" + encodeURIComponent(this.group)
          fetch(url).then(r => {
            unwrapError(r, () => { this.addNotification("Отправлен запрос на проверку для группы " + this.group) }, (e) => this.addNotification(e))
          }).catch(err => {
            this.addNotification("Ошибка: " + err)
            console.log(err);
          });
        }
        if (this.action == "deploy" || this.action == "destroy") {
          let url = "/api/deployment/deployments/" + deploymentId + "/" + this.action + "/group?group=" + encodeURIComponent(this.group) + "&force=" + (this.force && this.action == "destroy" ? '1' : '0')
          fetch(url).then(r => {
            unwrapError(r, () => { this.addNotification("Отправлен запрос на " + (this.action == "deploy" ? "развертывание" : "свертывание") + " для группы " + this.group) }, (e) => this.addNotification(e))
          }).catch(err => {
            this.addNotification("Ошибка: " + err)
            console.log(err);
          });
        }
        if (this.action == "turnon" || this.action == "turnoff") {
          let url = "/api/deployment/deployments/" + deploymentId + "/power/group?group=" + encodeURIComponent(this.group) + "&mask=" + encodeURIComponent(this.mask) + (this.action == "turnon" ? "&on" : "")
          fetch(url).then(r => {
            unwrapError(r, () => { this.addNotification("Отправлен запрос на " + (this.action == "turnon" ? 'включение' : 'выключение') + " для группы " + this.group) }, (e) => this.addNotification(e))
          }).catch(err => {
            this.addNotification("Ошибка: " + err)
            console.log(err);
          });
        }
        if (this.snapname.length > 0 && (this.action == "makesnap" || this.action == "delsnap" || this.action == "rollback")) {
          let url = "/api/deployment/deployments/" + deploymentId + "/snapshot/group?group=" + encodeURIComponent(this.group) + "&mask=" + encodeURIComponent(this.mask) + "&snapname=" + encodeURIComponent(this.snapname) + (this.action == "delsnap" ? "&delete" : "") + (this.action == "rollback" ? "&rollback" : "")
          fetch(url).then(r => {
            if (this.action == "makesnap") {
              unwrapError(r, () => { this.addNotification("Отправлен запрос на создание снапшота " + this.snapname + " для группы " + this.group) }, (e) => this.addNotification(e))
            } else if (this.action == "delsnap") {
              unwrapError(r, () => { this.addNotification("Отправлен запрос на удаление снапшота " + this.snapname + " для группы " + this.group) }, (e) => this.addNotification(e))
            } else {
              unwrapError(r, () => { this.addNotification("Отправлен запрос на откат до снапшота " + this.snapname + " для группы " + this.group) }, (e) => this.addNotification(e))
            }
          }).catch(err => {
            this.addNotification("Ошибка: " + err)
            console.log(err);
          });
        }
      }
    }))
  })
|] where
  defaultGroup = case group of
    Nothing                                        -> ""
    (Just (FoundGroup { groupName = groupName' })) -> T.unpack groupName'

genericInstanceActionForm :: Text -> Html
genericInstanceActionForm instanceKey = [shamlet|
<form .form @submit.prevent="" x-data="instanceActionFormData('#{preEscapedToMarkup instanceKey}')">
  <label .label> Выберите действие
  <div .control>
    <div .select>
      <select x-model="action">
        <option disabled> Выберите вариант
        <option value=makesnap> Сделать снапшот
        <option value=delsnap> Удалить снапшот
        <option value=rollback> Откатить стенды
        <option value=check> Запустить проверку
  <template *{[("x-if", "action == 'rollback' || action == 'makesnap' || action == 'delsnap'")]}>
    <div>
      <label .label> Маска действия
      <div .control>
        <input .input type=text x-model="mask">
        <a .help href=/docs/usage-guide/action-mask/> Как использовать маску
  <template *{[("x-if", "action == 'makesnap' || action == 'delsnap' || action == 'rollback'")]}>
    <div>
      <label .label> Название снапшота
      <div .control>
        <input .input type=text x-model="snapname">
  <button type=button .button.is-fullwidth @click="sendRequest"> Выполнить
|]

genericGroupActionForm :: Int -> [FoundGroup] -> Html
genericGroupActionForm templateId groups = [shamlet|
<form .form @submit.prevent="" x-data="groupDeploymentFormData(#{preEscapedToMarkup templateId})">
  <label .label> Целевая группа Keycloak
  <div .control>
    ^{genericLargeSelectForm "group" (map groupName groups)}
  <label .label> Выберите действие
  <div .control>
    <div .select>
      <select x-model="action">
        <option disabled> Выберите вариант
        <option value=deploy> Создать стенд
        <option value=destroy> Удалить стенд
        <option value=turnoff> Выключить стенд
        <option value=turnon> Включить стенд
        <option value=makesnap> Сделать снапшот
        <option value=delsnap> Удалить снапшот
        <option value=rollback> Откатить стенды
        <option value=check> Выполнить проверку
  <template *{[("x-if", "action == 'turnon' || action == 'turnoff' || action == 'rollback' || action == 'makesnap' || action == 'delsnap'")]}>
    <div>
      <label .label> Маска действия
      <div .control>
        <input .input type=text x-model="mask">
        <a .help href=/docs/usage-guide/action-mask/> Как использовать маску
  <template *{[("x-if", "action == 'makesnap' || action == 'delsnap' || action == 'rollback'")]}>
    <div>
      <label .label> Название снапшота
      <div .control>
        <input .input type=text x-model="snapname">
  <template *{[("x-if", "action == 'destroy'")]}>
    <div>
      <div .control>
        <label .checkbox>
          <input .checkbox type=checkbox x-model="force"> Форсировать удаление (игнорирование статусов развертывания)
  <template x-if="group == '' || group == null">
    <button type=button .button.is-danger.is-fullwidth disabled> Выберите группу!
  <template x-if="group != null && group.length > 0">
    <button type=button .button.is-fullwidth @click="sendRequest"> Выполнить
|]

imageUsageModalForm :: Int -> [JobserviceImageUsageData] -> Html
imageUsageModalForm amount usages = let
  modalValues = [(":class", "showed ? 'is-active' : ''")]
  in [shamlet|
<div x-data="{ showed: false }">
  <button type=button .button @click="showed = true"> #{amount}
  <div .modal *{modalValues}>
    <div .modal-background>
    <div .modal-content>
      <div .card.content.p-2>
        Используется в:
        <ul>
          $forall usage <- usages
            <li> #{ usedImageDeploymentName usage } - #{ usedImageDeploymentUserName usage }
    <button type=button @click="showed = false" .modal-close.is-large aria-label=close>
  |]

genericLargeFrontendSelectForm :: String -> String -> Html
genericLargeFrontendSelectForm bindTo iterOver = let
  variantValues = [("@click", bindTo <> "=v; showed = false")]
  modalValues = [(":class", "showed ? 'is-active' : ''")]
  in [shamlet|
<div x-data="{ showed: false, searchText: '' }">
  <div .control.is-fullwidth>
    <input .input.is-clickable type=text placeholder="Нажмите для выбора" readonly x-bind:value=#{preEscapedToMarkup bindTo} @click="showed = true">
  <div .modal *{modalValues}>
    <div .modal-background>
    <div .modal-content>
      <div .card>
        <input .input.is-clickable type=text placeholder=Поиск x-model=searchText>
        <template x-for="v in #{preEscapedToMarkup iterOver}">
          <template x-if="v.includes(searchText)">
            <button type=button .is-medium.is-fullwidth.button.py-2.my-2 *{variantValues} x-text=v>
    <button type=button @click="showed = false" .modal-close.is-large aria-label=close>
|]

genericLargeSelectForm :: String -> [Text] -> Html
genericLargeSelectForm bindTo values = let
  variantValues v = [("@click", bindTo <> "=\"" <> T.unpack v <> "\"; showed = false")]
  modalValues = [(":class", "showed ? 'is-active' : ''")]
  xData = [("x-data", "{showed:false, init() {" <> bindTo <> "=null" <>"}}")]
  in [shamlet|
<div *{xData}>
  <div .control.is-fullwidth>
    <input .input.is-clickable type=text placeholder="Нажмите для выбора" readonly x-model=#{preEscapedToMarkup bindTo} @click="showed = true">
  <div .modal *{modalValues}>
    <div .modal-background>
    <div .modal-content>
      <div .card>
        $forall v <- values
          <button type=button .is-medium.is-fullwidth.button.py-2.my-2 *{variantValues v}> #{v}
    <button type=button @click="showed = false" .modal-close.is-large aria-label=close>
|]

genericDeploymentForm = let
  indexKey :: [(String, String)]
  indexKey = [(":key", "index")]

  netIndexKey :: [(String, String)]
  netIndexKey = [(":key", "netIndex")]

  netTypeBind :: String -> [(String, String)]
  netTypeBind v = [(":selected", "net.type == " <> "'" <> v <> "'")]

  netSelectBind :: [(String, String)]
  netSelectBind = [(":selected", "vms[index]['networks'][netIndex]['type'] == avtype")]

  netNameBind :: [(String, String)]
  netNameBind = [(":selected", "vms[index]['networks'][netIndex]['name'] == network.name")]

  netNumberBind :: [(String, String)]
  netNumberBind = [(":selected", "vms[index]['networks'][netIndex]['number'] == i - 1")]
  in [shamlet|
<div .container x-data>
  <form .form.is-fullwidth x-data="formData" @submit.prevent="">
    <div .control>
      <label .label> Имя стенда
      <input .input type=text x-model="title">
    <template x-for="(obj, index) in vms" *{indexKey}>
      <template x-if="vms[index]">
        <div .box>
          <div .field>
            <label .label> Название VM
            <div .control>
              <input .input type="text" x-model="vms[index]['name']">
          <div .field>
            <label .label> Клонировать из
            #{genericLargeFrontendSelectForm "vms[index]['clone_from']" "templates"}
          <div .field>
            <label .label> Время ожидания после включения (в секундах)
            <div .control>
              <input .input type=number x-model.number="vms[index]['delay']">
          <div .field>
            <label .label> Стартовый снапшот
            <div .control>
              <input .input type=text x-model="vms[index]['initial_snapshot']">
            <p .help> В формате имени снапшота Proxmox. Выполняется после клонирования и конфигурации VM.
          <div .field>
            <label .label> Кол-во ядер
            <div .control>
              <input .input type=number x-model.number="vms[index]['cores']">
          <div .field>
            <label .label> Кол-во ОЗУ (в МБ)
            <div .control>
              <input .input type=number x-model.number="vms[index]['memory']">
          <div .field>
            <label .label> Лимит нагрузки CPU (в ядрах)
            <div .control>
              <input .input type=number step=0.1 x-model.number="vms[index]['cpu_limit']">
          <div .field>
            <label .label> Хранилище для копирования
            <div .control>
              <input .input type=text x-model="vms[index]['storage']">
            <p .help> При пустом значении выполняется Linked Clone
          <div .control>
            <label .checkbox>
              <input .checkbox type=checkbox x-model="vms[index]['available']">
              Доступна пользователю
          <div .control>
            <label .checkbox>
              <input .checkbox type=checkbox x-model="vms[index]['running']">
              Включить VM при развертывании
          <div .field>
            <label .label> (cloud-init) Логин пользователя
            <div .control>
              <input .input type=text x-model="vms[index]['cloudinit_user']">
            <p .help> Опциальное поле, требует поддержки cloudinit
          <div .field>
            <label .label> (cloud-init) Пароль пользователя
            <div .control>
              <input .input type=text x-model="vms[index]['cloudinit_password']">
            <p .help> Опциальное поле, требует поддержки cloudinit
          <div .field>
            <label .label> (cloud-init) DNS-резолвер
            <div .control>
              <input .input type=text x-model="vms[index]['cloudinit_dns']">
            <p .help> Опциальное поле, требует поддержки cloudinit
          <div .field>
            <label .label> (cloud-init) SSH ключи
            <div .control>
              <textarea .textarea placeholder="Публичные SSH-ключи" rows=5 x-model="vms[index]['cloudinit_sshkeys']">
            <p .help> Опциальное поле, требует поддержки cloudinit
          <p .label> Подключение дополнительных дисков
          <div x-data="diskForm(obj)">
            <div .is-flex.is-flex-direction-row.is-align-items-center.is-fullwidth>
              <input .input type=number x-model.number="number" placeholder="Номер диска">
              <div .select>
                <select x-model="selectedType">
                  <template x-for="avtype in allowedDiskTypes">
                    <option x-text="avtype">
              <input .input type=text x-model="size" placeholder="Размер диска">
              <input .input type=text x-model="storage" placeholder="Целевое хранилище">
            <button type=button .button @click="addDisk"> Добавить диск
            <p .label x-show="obj.disks.length > 0"> Добавленные диски
            <template x-for="(diskData, diskIndex) in vms[index]['disks']">
              <div .is-flex.is-flex-direction-row.is-align-items-center.is-fullwidth>
                <div .is-size-5>
                  <span x-text="diskData.type">
                  <span x-text="diskData.number">
                  <span> размером
                  <span x-text="diskData.size">
                  <span> на хранилище
                  <span x-text="diskData.storage">
                <button type=button .button.is-danger.ml-5 @click="removeDisk(diskIndex)"> Удалить
          <p .label> Добавление сетей
          <div .is-flex.is-flex-direction-row.is-align-items-center.is-fullwidth x-data="netForm(undefined, undefined)">
            <div .select.is-fullwidth>
              <select x-model="netname">
                <option value=""> Выберите сеть
                <template x-for="network in networks">
                  <option x-text="network.name">
            <div .select>
              <select x-model="nettype">
                <template x-for="avtype in interfaces">
                  <option x-text="avtype">
            <button type=button .button @click="addNetwork(vms[index])"> Подключить
          <template x-for="(netObj, netIndex) in vms[index]['networks']">
            <div x-data="netForm(vms[index], netIndex)">
              <p .label> Сеть <span x-text="netObj['name']">
              <div .is-flex.is-flex-direction-row.is-align-items-center.is-fullwidth>
                <div .select.is-fullwidth>
                  <select x-model="vms[index]['networks'][netIndex]['name']">
                    <option value=""> Выберите сеть
                    <template x-for="network in networks">
                      <option x-text="network.name" *{netNameBind}>
                <div .select>
                  <select x-model.number="vms[index]['networks'][netIndex]['number']">
                    <option value=""> -
                    <template x-for="i in 33">
                      <option x-text="i - 1" *{netNumberBind}>
                <div .select>
                  <select x-model="vms[index]['networks'][netIndex]['type']">
                    <template x-for="avtype in interfaces">
                      <option x-text="avtype" *{netSelectBind}>
                <div .select>
                  <select x-model="cloud_opts" x-on:change="cloudOptsChange">
                    <option value=""> Не устанавливать адрес
                    <option value="dhcp"> DHCP
                    <option value="manual"> Ручной адрес
                <button type=button .button @click="removeNetwork(vms[index], netObj)"> Удалить
              <template x-if="cloud_opts == 'manual' && vms[index]['networks'][netIndex]['number'] != null">
                <div .is-flex.is-flex-direction-row.is-align-items-center.is-fullwidth>
                  <input .input type="text" placeholder="IP-адрес" x-model.string="vms[index]['networks'][netIndex]['cloudinit_address']" minlength="7">
                  <input .input type="text" placeholder="Шлюз" x-model.string="vms[index]['networks'][netIndex]['cloudinit_gateway']" minlength="7">
          <div .is-flex.is-flex-direction-row.is-align-items-center>
            <div .p-3>
              <button type=button .button.is-danger @click="deleteVM(index)"> Удалить VM
            <div .p-3>
              <button type=button .button @click="moveVM(index, -1)"> Передвинуть выше
            <div .p-3>
              <button type=button .button @click="moveVM(index, 1)"> Передвинуть ниже
    <div .block>
      <button type=button .button.is-fullwidth @click="addVM()"> Добавить ВМ
    <div .block>
      <h2 .subtitle.is-5> Политика пользовательских снапшотов
      <div .control>
        <label .label> Квота снапшотов (шт.)
        <input .input type=number x-model.number="snapshotPolicy['quota']" min=0>
        <p .help> Если указан 0 или отрицательное число и выключен доступ ко всем шаблонам, пользователь не сможет откатывать виртуальные машины.
      <div .control>
        <label .checkbox>
          <input .checkbox type=checkbox x-model="snapshotPolicy['useAny']">
          Пользователь может откатываться от любых снапшотов, а не только собственных
      <div .control>
        <label .checkbox>
          <input .checkbox type=checkbox x-model="snapshotPolicy['deleteOwned']">
          Пользователь может удалить созданные им снапшоты
      <div .control>
        <label .checkbox>
          <input .checkbox type=checkbox x-model="snapshotPolicy['deleteAny']">
          Пользователь может удалять любые снапшоты, а не только созданные им
    <div .block x-data="{input: ''}">
      <h2 .subtitle.is-5> Список сетей
      <div .control>
        <label .label> Имя сети
        <input .input type="text" x-model="input">
      <button type=button .button.is-fullwidth @click="if (input.length > 0 && !networks.map(x => x.name).includes(input)) { networks.push({'type': 'sdn', 'name': input}); input = '' }"}> Добавить
      <template x-for="(net, netIndex) in networks" *{netIndexKey}>
        <div .is-flex.is-flex-direction-row.is-align-items-center.is-fullwidth>
          <p .pr-2 x-text="net.name">
          <div .select.is-fullwidth>
            <select x-model="net.type">
              <option value="existing" *{netTypeBind "existing"}> Существующий интерфейс
              <option value="sdn" *{netTypeBind "sdn"}> SDN-сеть
              <option value="bridge" *{netTypeBind "bridge"}> Linux Bridge
          <button type=button .button.is-danger @click="removeENet(netIndex)"> Удалить
    <div .block x-data={showFlags:[]}>
      <h2 .subtitle.is-5> Автопроверка (требует QEMU-агента на машинах)
      <div .control>
        <label .label> Окно активности (в секундах)
        <input .input type=number x-model.number="checkPolicy['activityWindow']">
        <p .help> Значение 0 отключает автопроверку. Определяет период времени, после которого после последнего подключения к стенду выполняется автоматическая проверка
      <div .control>
        <label .label> Задержка проверки (в секундах)
        <input .input type=number x-model.number="checkPolicy['checkDelay']">
        <p .help> Определяет период времени, который должен пройти между повторными запусками проверки.
      <div .control>
        <label .checkbox>
          <input .checkbox type=checkbox x-model="checkPolicy['shareCheckResults']">
          Пользователи видят результаты проверки
      <button type=button .button.is-fullwidth.is-link @click="criterions.splice(0,0,{'name': 'Критерий #' + (criterions.length + 1), 'runOn': '', 'shell': 'bash', 'script': 'exit 0'}); showFlags.splice(0,0,true);"> Добавить критерий
      <template x-if="criterions.length == 0">
        <article .message.is-link>
          <div .message-body>
            Критерии проверки пока не созданы!
      <template x-if="criterions.length != 0">
        <article .message.is-success>
          <div .message-body>
            Скрипт проверки в конце выполнения должен вернуть код выхода, равный зачтенным баллам! Успешное завершение скрипта приведет к выставлению 0 баллов.
      <template x-for="(obj, index) in criterions" *{indexKey}>
        <template x-if="criterions[index]">
          <div .box>
            <div .field>
              <label .label> Имя критерия (уникальное)
              <div .control>
                <input .input type="text" x-model="criterions[index]['name']">
              <template x-if="showFlags[index]">
                <div>
                  <label .label> Целевая машина
                  <div .control>
                    <input .input type="text" x-model="criterions[index]['runOn']">
                  <label .label> Интерпретатор скрипта
                  <div .control>
                    <input .input type="text" x-model="criterions[index]['shell']">
                  <p .help> По умолчанию - bash
                  <div .field>
                    <label .label> Скрипт
                    <div x-data>
                      <textarea x-init="const editor = CodeMirror.fromTextArea($el, {lineNumbers: true,tabSize: 4});editor.setValue(criterions[index]['script']);editor.on('change', () => {criterions[index]['script'] = editor.getValue();});">
            <div .buttons.columns.is-multiline>
              <div .column.is-6>
                <button type=button .button.is-fullwidth x-on:click="showFlags[index] = !showFlags[index]">
                  <template x-if="showFlags[index]">
                    <span> Скрыть
                  <template x-if="!showFlags[index]">
                    <span> Показать
              <div .column.is-6>
                <button type=button .button.is-danger.is-fullwidth @click="showFlags.splice(index, 1); criterions.splice(index, 1)"> Удалить
    <button type=button .button.is-success.is-fullwidth @click="sendRequest"> Создать стенд
|]
